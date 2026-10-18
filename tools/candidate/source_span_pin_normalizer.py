#!/usr/bin/env python3
"""Normalize a SourceSpan candidate wire tree to the frozen Crystal AST shape.

The wire format is intentionally parser-facing and source-byte based. This
module projects candidate-owned syntax trees; it does not parse or execute Crystal.
"""

from __future__ import annotations

from dataclasses import dataclass
import hashlib
from bisect import bisect_left
import importlib.util
import json
from pathlib import Path
import re
import sys
from typing import Any, Callable


class ProjectionError(ValueError):
    pass


_BLOCK_PARAMETER_SCHEMA = "call-block-params-v1"
_INDEX_WRITE_SCHEMA = "index-write-v1"
_SOURCE_ROOT_REQUIRE_PREFIX_SCHEMA = "source-root-require-prefix-v1"
_NOMINAL_IF_ELSE_SCHEMA = "nominal-if-else-v1"
_UNARY_NOT_SCHEMA = "unary-not-v1"
_BLOCK_AST_SCHEMA = "source-span-full-ast-block-v1"
_VISIBILITY_RECEIVER_METHOD_SCHEMA = "visibility-receiver-method-v1"
_VISIBILITY_MULTILINE_SIGNATURE_SCHEMA = "visibility-multiline-signature-v1"
_VISIBILITY_MULTILINE_SIGNATURE_PROFILE = "visibility-multiline-signature-full-ast-v1"
_EMPTY_TYPED_HASH_SCHEMA = "empty-typed-hash-v1"
_EMPTY_TYPED_HASH_PROFILE = "empty-typed-hash-full-ast-v1"
_EMPTY_TYPED_ARRAY_SCHEMA = "empty-typed-array-v1"
_EMPTY_TYPED_ARRAY_PROFILE = "empty-typed-array-full-ast-v1"
_EMPTY_TYPED_ARRAY_CONSUMER_PROFILE = "empty-typed-array-consumer-full-ast-v1"
_IS_A_PREDICATE_SCHEMA = "is-a-predicate-v1"
_IS_A_PREDICATE_PROFILE = "is-a-predicate-full-ast-v1"
_IS_A_PREDICATE_DEF_SCHEMA = "call-block-full-ast-v1"
_IS_A_PREDICATE_AST_SCHEMA = "generic-types-v2"
_IS_A_PREDICATE_UNION_SCHEMA = "union-type-v1"
_IS_A_PREDICATE_NOT_SCHEMA = "unary-not-v1"
_TERNARY_EXPRESSION_SCHEMA = "ternary-expression-v1"
_TERNARY_EXPRESSION_PROFILE = "ternary-expression-full-ast-v1"
_RAW_CHAR_LITERAL_SCHEMA = "raw-char-literal-v1"
_TUPLE_LITERAL_SCHEMA = "tuple-full-ast-v1"
_LOOP_TRANSFER_SCHEMA = "loop-transfer-full-ast-v1"
_FLOOR_DIVISION_SCHEMA = "floor-division-v1"
_DECIMAL_I64_SPELLING = re.compile(r"([+-]?)(0|[1-9](?:_?[0-9])*)_i64\Z")
_BARE_DECIMAL_SPELLING = re.compile(r"([+-]?)(0|[1-9](?:_?[0-9])*)\Z")
# Keep in sync with LexerKeywords::KEYWORDS. The source-span projection cannot
# import the Crystal lexer table, so only its value keywords are expression ends.
_CRYSTAL_KEYWORDS = frozenset(
    """
    abstract alias alignof annotation as as? asm begin break case class def do
    else elsif end ensure enum extend false for fun if in include
    instance_alignof instance_sizeof is_a? lib macro module next nil nil? of
    offsetof out pointerof private protected require rescue responds_to? return
    select self sizeof struct super then true type typeof uninitialized union
    unless until verbatim when while with yield
    """.split()
)
_CRYSTAL_VALUE_KEYWORDS = frozenset({"false", "nil", "self", "true"})


def _is_ascii_identifier_byte(value: int) -> bool:
    return (
        0x30 <= value <= 0x39
        or 0x41 <= value <= 0x5A
        or 0x61 <= value <= 0x7A
        or value == 0x5F
    )


def _decimal_i64_token_boundary(source: bytes, start: int, end: int) -> bool:
    preceding = source[start - 1] if start > 0 else None
    following = source[end] if end < len(source) else None
    return (
        (preceding is None or (preceding < 0x80 and not _is_ascii_identifier_byte(preceding)))
        and (following is None or (
            following < 0x80
            and not _is_ascii_identifier_byte(following)
            and following not in b"?!"
        ))
    )


def _crystal_identifier_continue(character: str) -> bool:
    # Match the scanner/layout identifier rule: ASCII identifier characters,
    # plus any non-ASCII codepoint above U+009F. Callers use this for a decoded
    # non-ASCII codepoint at a token boundary.
    return bool(character) and ord(character) > 0x9F


def _crystal_identifier_start(character: str) -> bool:
    return bool(character) and ord(character) > 0x9F


def _unicode_character_before(source: bytes, offset: int) -> str | None:
    start = offset - 1
    while start > max(0, offset - 4) and source[start] & 0xC0 == 0x80:
        start -= 1
    try:
        character = source[start:offset].decode("utf-8")
    except UnicodeDecodeError:
        return ""
    return character if len(character) == 1 else ""


def _identifier_like_token_before(source: bytes, end: int) -> bytes:
    cursor = end
    while cursor > 0:
        preceding = source[cursor - 1]
        if preceding < 0x80:
            if _is_ascii_identifier_byte(preceding):
                cursor -= 1
                continue
            break

        character = _unicode_character_before(source, cursor)
        if character is None or not character or ord(character) <= 0x9F:
            break
        cursor -= len(character.encode("utf-8"))
    return source[cursor:end]


def _unicode_character_at(source: bytes, offset: int) -> str | None:
    if offset >= len(source):
        return None
    first = source[offset]
    if first < 0x80:
        return chr(first)
    if first & 0xE0 == 0xC0:
        width = 2
    elif first & 0xF0 == 0xE0:
        width = 3
    elif first & 0xF8 == 0xF0:
        width = 4
    else:
        return ""
    try:
        character = source[offset : offset + width].decode("utf-8")
    except UnicodeDecodeError:
        return ""
    return character if len(character) == 1 else ""


def _expression_ending_before_sign(source: bytes, sign: int) -> bool:
    cursor = sign - 1
    while cursor >= 0 and source[cursor] in (0x20, 0x09):
        cursor -= 1
    if cursor < 0:
        return False

    preceding = source[cursor]
    if preceding < 0x80:
        if preceding in (0x22, 0x27, 0x29, 0x5D, 0x7D):
            return True
        if not _is_ascii_identifier_byte(preceding):
            return False

        identifier = _identifier_like_token_before(source, cursor + 1)
        try:
            keyword = identifier.decode("ascii")
        except UnicodeDecodeError:
            return True
        if keyword in _CRYSTAL_KEYWORDS:
            return keyword in _CRYSTAL_VALUE_KEYWORDS
        return True

    character = _unicode_character_before(source, cursor + 1)
    return character is not None and bool(character) and ord(character) > 0x9F


def _dot_starts_member_or_range(source: bytes, dot: int) -> bool:
    if dot + 1 >= len(source):
        return False
    following = source[dot + 1]
    if following == 0x2E:
        return True
    if following < 0x80:
        return following == 0x5F or 0x41 <= following <= 0x5A or 0x61 <= following <= 0x7A
    character = _unicode_character_at(source, dot + 1)
    return character is not None and _crystal_identifier_start(character)


def _bare_decimal_token_boundary(source: bytes, start: int, end: int) -> bool:
    if start < 0 or end > len(source) or start >= end:
        return False

    preceding = source[start - 1] if start > 0 else None
    if preceding == 0x2E:
        # A numeric slice after one dot may be the tail of a fractional token.
        # Two contiguous dots retain their separate range-punctuation owner.
        if start < 2 or source[start - 2] != 0x2E:
            return False
    elif preceding is not None:
        if preceding < 0x80:
            if _is_ascii_identifier_byte(preceding):
                return False
            if preceding in (0x2B, 0x2D) and source[start] not in (0x2B, 0x2D):
                if not _expression_ending_before_sign(source, start - 1):
                    return False
        else:
            character = _unicode_character_before(source, start)
            if character == "" or (character is not None and _crystal_identifier_continue(character)):
                return False

    following = source[end] if end < len(source) else None
    if following == 0x2E:
        return _dot_starts_member_or_range(source, end)
    if following is not None:
        if following < 0x80:
            if _is_ascii_identifier_byte(following) or following == 0x3F:
                return False
            if following == 0x21 and (end + 1 >= len(source) or source[end + 1] != 0x3D):
                return False
        else:
            character = _unicode_character_at(source, end)
            if character == "" or (character is not None and _crystal_identifier_continue(character)):
                return False
    return True


def _raw_char_literal_module() -> Any:
    module_name = "_adamas_source_span_raw_char_literal_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_raw_char_literal_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the raw CharLiteral projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _method_keyword_separator_module() -> Any:
    module_name = "_adamas_source_span_method_keyword_separator_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_method_keyword_separator_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("could not load the method keyword separator projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _is_a_predicate_module() -> Any:
    module_name = "_adamas_is_a_predicate_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("is_a_predicate_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the IsA predicate projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _validate_is_a_predicate_profile(
    *,
    profile: str,
    is_a_predicate_schema: str | None,
    def_field_schema: str,
    ast_field_schema: str,
    union_type_schema: str | None,
    unary_not_schema: str | None,
    selectors: dict[str, Any],
) -> str:
    module = _is_a_predicate_module()
    try:
        return module.validate_profile_tuple(
            profile=profile,
            is_a_predicate_schema=is_a_predicate_schema,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            union_type_schema=union_type_schema,
            unary_not_schema=unary_not_schema,
            selectors=selectors,
        )
    except module.IsAPredicateProjectionError as error:
        raise ProjectionError(str(error)) from error


def _ternary_expression_module() -> Any:
    module_name = "_adamas_ternary_expression_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("ternary_expression_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the ternary expression projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _while_projection_module() -> Any:
    module_name = "_adamas_source_span_while_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_while_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the method While projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _function_control_flow_projection_module() -> Any:
    module_name = "_adamas_source_span_function_control_flow_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_function_control_flow_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the FunctionDef control-flow projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _implicit_method_call_block_projection_module() -> Any:
    module_name = "_adamas_source_span_implicit_method_call_block_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_implicit_method_call_block_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the implicit method-call Block projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _break_next_projection_module() -> Any:
    module_name = "_adamas_source_span_break_next_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_break_next_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the Break/Next source-span projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _elsif_chain_projection_module() -> Any:
    """Load the isolated source-authenticated linked-If projection guard."""
    module_name = "_adamas_source_span_elsif_chain_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_elsif_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the source-authenticated If-chain projector")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _return_while_projection_module() -> Any:
    """Load immutable complete-root facts for ordinary method Return/While routes."""
    module_name = "_adamas_source_span_return_while_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_return_while_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the source-authenticated Return/While projector")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _assignment_rhs_if_projection_module() -> Any:
    """Load the narrow source-authenticated assignment-RHS If projector."""
    module_name = "_adamas_source_span_assignment_rhs_if_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_assignment_rhs_if_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the assignment-RHS If source-span projector")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


def _receiver_brace_control_module() -> Any:
    """Load the unconditional source-authenticated postfix-brace guard."""
    module_name = "_adamas_source_span_receiver_brace_control_validation"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_closure_candidate_tree") / "receiver_brace_control_validation.py"
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the receiver-brace source validation helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


def _tuple_literal_projection_module() -> Any:
    """Load the shared source-owning TupleLiteral validator."""
    module_name = "_adamas_source_span_tuple_literal_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("tuple_literal_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the TupleLiteral source projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


def _generic_value_projection_module() -> Any:
    """Load the focused source-owned GenericApplication projection helper."""
    module_name = "_adamas_source_span_generic_value_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_generic_value_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the GenericApplication source projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


def _require_receiver_brace_control_selector(
    *, profile: str, def_field_schema: str, ast_field_schema: str,
    block_parameter_schema: str | None, block_ast_schema: str | None,
) -> None:
    if (
        profile != "source-span"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or block_parameter_schema != "call-block-params-v1"
        or block_ast_schema != "source-span-full-ast-block-v1"
    ):
        raise ProjectionError(
            "source-authenticated postfix receiver-brace control requires the complete "
            "source-span call-block-params-v1 full-AST selector tuple"
        )


def _floor_division_projection_module() -> Any:
    module_name = "_adamas_source_span_floor_division_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_floor_division_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the floor-division source projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _local_op_assign_projection_module() -> Any:
    module_name = "_adamas_source_span_local_op_assign_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_local_op_assign_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the local OpAssign source projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _named_call_arguments_projection_module() -> Any:
    """Load the explicit complete-root named-call projection plan helper."""
    module_name = "_adamas_source_span_named_call_arguments_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("source_span_named_call_arguments_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the named-call source-span projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except BaseException:
        sys.modules.pop(module_name, None)
        raise
    return module


def _validate_floor_division_schema_tuple(
    *,
    profile: str | None,
    floor_division_schema: str | None,
    def_field_schema: str,
    ast_field_schema: str,
) -> None:
    if floor_division_schema not in {None, _FLOOR_DIVISION_SCHEMA}:
        raise ProjectionError(f"unknown floor-division projection schema: {floor_division_schema}")
    if floor_division_schema is None:
        return
    if (
        profile not in {None, "source-span"}
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
    ):
        raise ProjectionError(
            "floor-division-v1 requires source-span with call-block-full-ast-v1 Def and generic-types-v2 AST schemas"
        )


def _validate_loop_transfer_schema_tuple(
    *,
    profile: str,
    loop_transfer_schema: str | None,
    def_field_schema: str,
    ast_field_schema: str,
    block_parameter_schema: str | None,
    block_ast_schema: str | None,
    unary_not_schema: str | None,
    other_selectors: dict[str, Any],
) -> None:
    if loop_transfer_schema not in {None, _LOOP_TRANSFER_SCHEMA}:
        raise ProjectionError(f"unknown loop-transfer projection schema: {loop_transfer_schema}")
    if loop_transfer_schema is None:
        return
    if (
        profile != "source-span"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
    ):
        raise ProjectionError(
            "loop-transfer-full-ast-v1 requires source-span / call-block-full-ast-v1 / generic-types-v2"
        )
    callback_selectors = (block_parameter_schema, block_ast_schema, unary_not_schema)
    if any(value is not None for value in callback_selectors) and callback_selectors != (
        _BLOCK_PARAMETER_SCHEMA,
        _BLOCK_AST_SCHEMA,
        _UNARY_NOT_SCHEMA,
    ):
        raise ProjectionError(
            "loop-transfer callback projection requires the complete call-block-params-v1 / "
            "source-span-full-ast-block-v1 / unary-not-v1 tuple"
        )
    selected = [name for name, value in other_selectors.items() if value is not None]
    if selected:
        raise ProjectionError(
            "loop-transfer-full-ast-v1 does not compose with other owner selectors: "
            + ", ".join(sorted(selected))
        )


def _validate_ternary_expression_profile(
    *,
    profile: str,
    ternary_expression_schema: str | None,
    is_a_predicate_schema: str | None,
    def_field_schema: str,
    ast_field_schema: str,
    union_type_schema: str | None,
    unary_not_schema: str | None,
    selectors: dict[str, Any],
) -> str:
    module = _ternary_expression_module()
    try:
        return module.validate_profile_tuple(
            profile=profile,
            ternary_expression_schema=ternary_expression_schema,
            is_a_predicate_schema=is_a_predicate_schema,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            union_type_schema=union_type_schema,
            unary_not_schema=unary_not_schema,
            selectors=selectors,
        )
    except module.TernaryProjectionError as error:
        raise ProjectionError(str(error)) from error


def _empty_typed_hash_module() -> Any:
    module_name = "_adamas_empty_typed_hash_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("empty_typed_hash_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the empty typed-hash projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _validate_empty_typed_hash_profile(
    *,
    profile: str,
    empty_typed_hash_schema: str | None,
    def_field_schema: str,
    ast_field_schema: str,
    selectors: dict[str, Any],
) -> str:
    module = _empty_typed_hash_module()
    try:
        known = {
            "visibility_multiline_signature_schema", "method_ivar_generic_parameter_schema",
            "union_type_schema", "method_ivar_assignment_schema",
        }
        route = module.validate_profile_tuple(
            profile=profile,
            empty_typed_hash_schema=empty_typed_hash_schema,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            selectors={name: value for name, value in selectors.items() if name in known},
        )
        _validate_no_other_empty_hash_selectors(selectors)
        return route
    except module.EmptyTypedHashProjectionError as error:
        raise ProjectionError(str(error)) from error


def _validate_no_other_empty_hash_selectors(selectors: dict[str, Any]) -> None:
    allowed = {
        "visibility_multiline_signature_schema", "method_ivar_generic_parameter_schema",
        "union_type_schema", "method_ivar_assignment_schema",
    }
    if any(value is not None for name, value in selectors.items() if name not in allowed):
        raise ProjectionError("empty typed hash cannot compose with another owner selector")


def _empty_typed_array_module() -> Any:
    module_name = "_adamas_empty_typed_array_projection"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    path = Path(__file__).with_name("empty_typed_array_projection.py")
    spec = importlib.util.spec_from_file_location(module_name, path)
    if spec is None or spec.loader is None:
        raise ProjectionError("cannot load the empty typed-Array projection helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _validate_empty_typed_array_profile(
    *,
    profile: str,
    empty_typed_array_schema: str | None,
    empty_typed_hash_schema: str | None,
    def_field_schema: str,
    ast_field_schema: str,
    selectors: dict[str, Any],
) -> str:
    module = _empty_typed_array_module()
    try:
        return module.validate_profile_tuple(
            profile=profile,
            empty_typed_array_schema=empty_typed_array_schema,
            empty_typed_hash_schema=empty_typed_hash_schema,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            selectors=selectors,
        )
    except module.EmptyTypedArrayProjectionError as error:
        raise ProjectionError(str(error)) from error


def _unrelated_schema_selectors(values: dict[str, Any]) -> dict[str, Any]:
    """Return selectors outside the exact SourceSpan Block/visibility tuple."""
    tuple_fields = {
        "def_field_schema",
        "ast_field_schema",
        "block_parameter_schema",
        "block_ast_schema",
        "visibility_receiver_method_schema",
        "unary_not_schema",
    }
    return {
        name: value
        for name, value in values.items()
        if name.endswith("_schema") and name not in tuple_fields
    }


def _is_exact_source_span_block_visibility_method_composition(
    *,
    profile: Any,
    def_field_schema: str,
    ast_field_schema: str,
    block_parameter_schema: str | None,
    block_ast_schema: str | None,
    visibility_receiver_method_schema: str | None,
    unary_not_schema: str | None,
    other_selectors: dict[str, Any] | None,
) -> bool:
    """Recognize only the measured six-field Block/visibility composition."""
    return (
        profile == "source-span"
        and def_field_schema == "call-block-full-ast-v1"
        and ast_field_schema == "generic-types-v2"
        and block_parameter_schema == _BLOCK_PARAMETER_SCHEMA
        and block_ast_schema == _BLOCK_AST_SCHEMA
        and visibility_receiver_method_schema == _VISIBILITY_RECEIVER_METHOD_SCHEMA
        and unary_not_schema is None
        and type(other_selectors) is dict
        and all(value is None for value in other_selectors.values())
    )


def _case_visibility_other_schema_selectors(values: dict[str, Any]) -> dict[str, Any]:
    """Return schema selectors outside the exact Case/visible-self tuple."""
    tuple_fields = {
        "def_field_schema",
        "ast_field_schema",
        "visibility_receiver_method_schema",
        "case_schema",
    }
    return {
        name: value
        for name, value in values.items()
        if name.endswith("_schema") and name not in tuple_fields
    }


def _is_exact_source_span_case_visibility_method_composition(
    *,
    profile: Any,
    def_field_schema: str,
    ast_field_schema: str,
    visibility_receiver_method_schema: str | None,
    case_schema: str | None,
    return_while_mode: str | None,
    other_selectors: dict[str, Any] | None,
) -> bool:
    """Recognize only the closed Case plus visible-self method composition."""
    return (
        profile == "source-span"
        and def_field_schema == "call-block-full-ast-v1"
        and ast_field_schema == "call-block-full-ast-v1"
        and visibility_receiver_method_schema == _VISIBILITY_RECEIVER_METHOD_SCHEMA
        and case_schema == "case-when-full-ast-v1"
        and return_while_mode is None
        and type(other_selectors) is dict
        and all(value is None for value in other_selectors.values())
    )


def _named_call_visibility_other_schema_selectors(values: dict[str, Any]) -> dict[str, Any]:
    """Return selectors outside the exact named-call/visible-self tuple."""
    tuple_fields = {
        "def_field_schema",
        "ast_field_schema",
        "named_call_arguments_schema",
        "visibility_receiver_method_schema",
    }
    return {
        name: value
        for name, value in values.items()
        if name.endswith("_schema") and name not in tuple_fields
    }


def _is_exact_source_span_named_call_visibility_method_composition(
    *,
    profile: Any,
    def_field_schema: str,
    ast_field_schema: str,
    named_call_arguments_schema: str | None,
    visibility_receiver_method_schema: str | None,
    return_while_mode: str | None,
    other_selectors: dict[str, Any] | None,
) -> bool:
    """Recognize only the measured named-call plus visible-self owner tuple."""
    return (
        profile == "source-span"
        and def_field_schema == "call-block-full-ast-v1"
        and ast_field_schema == "generic-types-v2"
        and named_call_arguments_schema == "named-call-arguments-v1"
        and visibility_receiver_method_schema == _VISIBILITY_RECEIVER_METHOD_SCHEMA
        and return_while_mode is None
        and type(other_selectors) is dict
        and all(value is None for value in other_selectors.values())
    )


def _validate_block_ast_schema(
    *,
    profile: Any,
    def_field_schema: str,
    ast_field_schema: str,
    block_parameter_schema: str | None,
    block_ast_schema: str | None,
    unary_not_schema: str | None,
    property_schema: str | None,
    nominal_constant_schema: str | None,
    union_type_schema: str | None,
    method_ivar_assignment_schema: str | None,
    method_ivar_generic_parameter_schema: str | None,
    index_read_schema: str | None,
    visibility_receiver_method_schema: str | None,
    visibility_receiver_class_variable_schema: str | None,
    index_write_schema: str | None,
    case_schema: str | None,
    case_control_schema: str | None,
    shorthand_block_schema: str | None,
    source_root_require_prefix_schema: str | None,
    nominal_if_else_schema: str | None,
    other_selectors: dict[str, Any] | None = None,
) -> bool:
    if block_ast_schema not in {None, _BLOCK_AST_SCHEMA}:
        raise ProjectionError(f"unknown Block AST field schema: {block_ast_schema}")
    if block_ast_schema is None:
        return False
    exact_visibility_composition = _is_exact_source_span_block_visibility_method_composition(
        profile=profile,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        block_parameter_schema=block_parameter_schema,
        block_ast_schema=block_ast_schema,
        visibility_receiver_method_schema=visibility_receiver_method_schema,
        unary_not_schema=unary_not_schema,
        other_selectors=other_selectors,
    )
    if (
        profile != "source-span"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or block_parameter_schema != _BLOCK_PARAMETER_SCHEMA
        or unary_not_schema not in {None, _UNARY_NOT_SCHEMA}
        or property_schema is not None
        or nominal_constant_schema is not None
        or union_type_schema is not None
        or method_ivar_assignment_schema is not None
        or method_ivar_generic_parameter_schema is not None
        or index_read_schema is not None
        or (
            visibility_receiver_method_schema is not None
            and not exact_visibility_composition
        )
        or visibility_receiver_class_variable_schema is not None
        or index_write_schema is not None
        or case_schema is not None
        or case_control_schema is not None
        or shorthand_block_schema is not None
        or source_root_require_prefix_schema is not None
        or nominal_if_else_schema is not None
    ):
        raise ProjectionError(
            "source-span-full-ast-block-v1 requires source-span / call-block-full-ast-v1 / "
            "generic-types-v2 / call-block-params-v1 and may compose only with unary-not-v1 "
            "or the exact visibility-receiver-method-v1 tuple"
        )
    return True


def _validate_unary_not_schema(
    *,
    profile: Any,
    def_field_schema: str,
    ast_field_schema: str,
    property_schema: str | None,
    nominal_constant_schema: str | None,
    union_type_schema: str | None,
    method_ivar_assignment_schema: str | None,
    method_ivar_generic_parameter_schema: str | None,
    index_read_schema: str | None,
    visibility_receiver_method_schema: str | None,
    visibility_receiver_class_variable_schema: str | None,
    block_parameter_schema: str | None,
    index_write_schema: str | None,
    case_schema: str | None,
    case_control_schema: str | None,
    shorthand_block_schema: str | None,
    source_root_require_prefix_schema: str | None,
    nominal_if_else_schema: str | None,
    unary_not_schema: str | None,
) -> bool:
    if unary_not_schema not in {None, _UNARY_NOT_SCHEMA}:
        raise ProjectionError(f"unknown unary Not projection schema: {unary_not_schema}")
    if unary_not_schema is None:
        return False
    if (
        profile != "source-span"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or property_schema is not None
        or nominal_constant_schema is not None
        or union_type_schema is not None
        or method_ivar_assignment_schema is not None
        or method_ivar_generic_parameter_schema is not None
        or index_read_schema is not None
        or visibility_receiver_method_schema is not None
        or visibility_receiver_class_variable_schema is not None
        or index_write_schema is not None
        or case_schema is not None
        or case_control_schema is not None
        or shorthand_block_schema is not None
        or block_parameter_schema not in {None, _BLOCK_PARAMETER_SCHEMA}
        or source_root_require_prefix_schema not in {None, _SOURCE_ROOT_REQUIRE_PREFIX_SCHEMA}
        or nominal_if_else_schema not in {None, _NOMINAL_IF_ELSE_SCHEMA}
    ):
        raise ProjectionError(
            "unary-not-v1 requires source-span / call-block-full-ast-v1 / generic-types-v2 "
            "and may compose only with the separately validated block-parameter, root-Require, "
            "or nominal-if selectors"
        )
    return True


def _validate_visibility_multiline_signature_schema(
    *,
    profile: Any,
    def_field_schema: str,
    ast_field_schema: str,
    visibility_multiline_signature_schema: str | None,
    union_type_schema: str | None,
    method_ivar_generic_parameter_schema: str | None,
    case_schema: str | None,
    case_control_schema: str | None,
    property_schema: str | None,
    nominal_constant_schema: str | None,
    method_ivar_assignment_schema: str | None,
    index_read_schema: str | None,
    visibility_receiver_method_schema: str | None,
    visibility_receiver_class_variable_schema: str | None,
    shorthand_block_schema: str | None,
    block_parameter_schema: str | None,
    block_ast_schema: str | None,
    index_write_schema: str | None,
    source_root_require_prefix_schema: str | None,
    nominal_if_else_schema: str | None,
    unary_not_schema: str | None,
) -> bool:
    if visibility_multiline_signature_schema not in {None, _VISIBILITY_MULTILINE_SIGNATURE_SCHEMA}:
        raise ProjectionError(
            "unknown visibility multiline signature projection schema: "
            f"{visibility_multiline_signature_schema}"
        )
    if visibility_multiline_signature_schema is None:
        if profile == _VISIBILITY_MULTILINE_SIGNATURE_PROFILE:
            raise ProjectionError(
                f"{_VISIBILITY_MULTILINE_SIGNATURE_PROFILE} requires its explicit selector"
            )
        return False
    if (
        profile != _VISIBILITY_MULTILINE_SIGNATURE_PROFILE
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or union_type_schema not in {None, "union-type-v1"}
        or method_ivar_generic_parameter_schema not in {None, "method-ivar-generic-parameter-v1"}
        or any(selector is not None for selector in (
            case_schema, case_control_schema, property_schema, nominal_constant_schema,
            method_ivar_assignment_schema, index_read_schema,
            visibility_receiver_method_schema, visibility_receiver_class_variable_schema,
            shorthand_block_schema, block_parameter_schema, block_ast_schema, index_write_schema,
            source_root_require_prefix_schema, nominal_if_else_schema, unary_not_schema,
        ))
    ):
        raise ProjectionError(
            "visibility-multiline-signature-v1 requires its full-AST profile and "
            "call-block-full-ast-v1/generic-types-v2; only union-type-v1 and "
            "method-ivar-generic-parameter-v1 may compose"
        )
    return True


def _validate_source_root_require_prefix_schema(
    *,
    profile: Any,
    def_field_schema: str,
    ast_field_schema: str,
    property_schema: str | None,
    nominal_constant_schema: str | None,
    union_type_schema: str | None,
    method_ivar_assignment_schema: str | None,
    method_ivar_generic_parameter_schema: str | None,
    index_read_schema: str | None,
    visibility_receiver_method_schema: str | None,
    visibility_receiver_class_variable_schema: str | None,
    block_parameter_schema: str | None,
    index_write_schema: str | None,
    case_schema: str | None,
    case_control_schema: str | None,
    shorthand_block_schema: str | None,
    source_root_require_prefix_schema: str | None,
    nominal_if_else_schema: str | None,
    unary_not_schema: str | None,
) -> bool:
    if source_root_require_prefix_schema not in {None, _SOURCE_ROOT_REQUIRE_PREFIX_SCHEMA}:
        raise ProjectionError(
            "unknown source-root Require-prefix projection schema: "
            f"{source_root_require_prefix_schema}"
        )
    if nominal_if_else_schema not in {None, _NOMINAL_IF_ELSE_SCHEMA}:
        raise ProjectionError(f"unknown nominal If/else projection schema: {nominal_if_else_schema}")
    if source_root_require_prefix_schema is None and nominal_if_else_schema is None:
        return False
    if (
        profile != "source-span"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or property_schema is not None
        or nominal_constant_schema is not None
        or union_type_schema is not None
        or method_ivar_assignment_schema is not None
        or method_ivar_generic_parameter_schema is not None
        or index_read_schema is not None
        or visibility_receiver_method_schema is not None
        or visibility_receiver_class_variable_schema is not None
        or block_parameter_schema is not None
        or unary_not_schema not in {None, _UNARY_NOT_SCHEMA}
        or index_write_schema is not None
        or case_schema is not None
        or case_control_schema is not None
        or shorthand_block_schema is not None
    ):
        raise ProjectionError(
            "source-root-require-prefix-v1 and nominal-if-else-v1 require the exact source-span / "
            "call-block-full-ast-v1 / generic-types-v2 tuple without unrelated owner selectors"
        )
    return True


def _validate_index_write_schema_tuple(
    *,
    profile: Any,
    def_field_schema: str,
    ast_field_schema: str,
    property_schema: str | None,
    nominal_constant_schema: str | None,
    union_type_schema: str | None,
    method_ivar_assignment_schema: str | None,
    method_ivar_generic_parameter_schema: str | None,
    index_read_schema: str | None,
    visibility_receiver_method_schema: str | None,
    visibility_receiver_class_variable_schema: str | None,
    block_parameter_schema: str | None,
    case_schema: str | None,
    case_control_schema: str | None,
    shorthand_block_schema: str | None,
    index_write_schema: str | None,
) -> bool:
    if index_write_schema not in {None, _INDEX_WRITE_SCHEMA}:
        raise ProjectionError(f"unknown indexed-write projection schema: {index_write_schema}")
    if index_write_schema is None:
        return False
    if (
        profile != "source-span"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or block_parameter_schema != _BLOCK_PARAMETER_SCHEMA
        or property_schema is not None
        or nominal_constant_schema is not None
        or union_type_schema is not None
        or method_ivar_assignment_schema is not None
        or method_ivar_generic_parameter_schema is not None
        or index_read_schema is not None
        or visibility_receiver_method_schema is not None
        or visibility_receiver_class_variable_schema is not None
        or case_schema is not None
        or case_control_schema is not None
        or shorthand_block_schema is not None
    ):
        raise ProjectionError(
            "index-write-v1 requires the exact source-span / call-block-full-ast-v1 / generic-types-v2 / "
            "call-block-params-v1 tuple without other owner selectors"
        )
    return True


def _normalize_block_parameter_schema(
    ast_field_schema: str,
    block_parameter_schema: str | None,
) -> tuple[str, str | None]:
    """Keep the external block schema isolated over the generic AST vocabulary."""
    if block_parameter_schema not in {None, _BLOCK_PARAMETER_SCHEMA}:
        raise ProjectionError(f"unknown block parameter projection schema: {block_parameter_schema}")
    if ast_field_schema == _BLOCK_PARAMETER_SCHEMA:
        if block_parameter_schema not in {None, _BLOCK_PARAMETER_SCHEMA}:
            raise ProjectionError("call-block-params-v1 cannot combine incompatible block schema selectors")
        return "generic-types-v2", _BLOCK_PARAMETER_SCHEMA
    return ast_field_schema, block_parameter_schema


def _build_shorthand_projection_plan(source: bytes, root: dict[str, Any]) -> Any:
    """Load the receiver-shorthand owner proof only for its isolated selector."""
    module_name = "_adamas_source_span_shorthand_block_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_shorthand_block_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the receiver-shorthand source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    try:
        return module.build_projection_plan(source, root)
    except module.ShorthandProjectionError as error:
        raise ProjectionError(str(error)) from error


def _build_unary_not_source_index(source: bytes) -> Any:
    """Load the narrow source-origin index only for the unary-Not selector."""
    module_name = "_adamas_source_span_not_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_not_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the unary-Not source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    try:
        return module.build_source_index(source)
    except module.NotProjectionError as error:
        raise ProjectionError(str(error)) from error


def _build_not_call_block_ownership_plan(projector: Any, root: dict[str, Any]) -> Any | None:
    """Build the exact-root leading-Not ownership certificate, when present."""
    if projector._unary_not_source_index is None:
        projector._unary_not_source_index = _build_unary_not_source_index(projector.source)
    module = sys.modules.get("_adamas_source_span_not_projection")
    if module is None:
        raise ProjectionError("unary-Not ownership projector was not loaded")
    try:
        return module.build_call_block_ownership_plan(
            projector,
            root,
            projector._unary_not_source_index,
        )
    except module.NotProjectionError as error:
        raise ProjectionError(str(error)) from error


def validate_fixture_profile(
    profile: Any,
    *,
    def_field_schema: str,
    ast_field_schema: str,
    is_a_predicate_schema: str | None = None,
    ternary_expression_schema: str | None = None,
    empty_typed_hash_schema: str | None = None,
    empty_typed_array_schema: str | None = None,
    property_schema: str | None,
    nominal_constant_schema: str | None = None,
    union_type_schema: str | None = None,
    method_ivar_assignment_schema: str | None = None,
    method_ivar_generic_parameter_schema: str | None = None,
    index_read_schema: str | None = None,
    visibility_receiver_method_schema: str | None = None,
    visibility_receiver_class_variable_schema: str | None = None,
    block_parameter_schema: str | None = None,
    block_ast_schema: str | None = None,
    index_write_schema: str | None = None,
    case_schema: str | None = None,
    case_control_schema: str | None = None,
    shorthand_block_schema: str | None = None,
    source_root_require_prefix_schema: str | None = None,
    nominal_if_else_schema: str | None = None,
    elsif_chain_schema: str | None = None,
    assignment_rhs_if_schema: str | None = None,
    nominal_unless_else_schema: str | None = None,
    unary_not_schema: str | None = None,
    visibility_multiline_signature_schema: str | None = None,
    floor_division_schema: str | None = None,
    function_control_flow_schema: str | None = None,
    implicit_method_call_block_schema: str | None = None,
    generic_value_schema: str | None = None,
) -> None:
    """Admit only the frozen fixture profiles and their explicit selectors."""
    generic_value_module = _generic_value_projection_module()
    try:
        generic_value_module.validate_selector(
            generic_value_schema,
            profile=profile,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            other_selectors={
                name: value
                for name, value in locals().items()
                if name.endswith("_schema")
                and name not in {"generic_value_schema", "def_field_schema", "ast_field_schema"}
            },
        )
    except generic_value_module.GenericValueProjectionError as error:
        raise ProjectionError(str(error)) from error
    # Older profile validators consume an intentionally closed selector set.
    generic_value_schema = None
    if implicit_method_call_block_schema is not None:
        module = _implicit_method_call_block_projection_module()
        try:
            module.validate_profile(
                implicit_method_call_block_schema,
                profile,
                def_field_schema,
                ast_field_schema,
                block_parameter_schema,
                block_ast_schema,
                visibility_receiver_method_schema,
                function_control_flow_schema,
                {
                    name: value
                    for name, value in locals().items()
                    if name.endswith("_schema")
                    and name not in {
                        "implicit_method_call_block_schema",
                        "function_control_flow_schema",
                        "def_field_schema",
                        "ast_field_schema",
                        "block_parameter_schema",
                        "block_ast_schema",
                        "visibility_receiver_method_schema",
                    }
                },
            )
        except module.ImplicitMethodCallBlockProjectionError as error:
            raise ProjectionError(str(error)) from error
        return
    if function_control_flow_schema is not None:
        module = _function_control_flow_projection_module()
        try:
            module.validate_function_control_flow_profile(
                function_control_flow_schema,
                profile,
                def_field_schema,
                ast_field_schema,
                block_parameter_schema,
                block_ast_schema,
                visibility_receiver_method_schema,
                {
                    name: value
                    for name, value in locals().items()
                    if name.endswith("_schema")
                    and name not in {
                        "function_control_flow_schema",
                        "def_field_schema",
                        "ast_field_schema",
                        "block_parameter_schema",
                        "block_ast_schema",
                        "visibility_receiver_method_schema",
                    }
                },
            )
        except module.FunctionControlFlowProjectionError as error:
            raise ProjectionError(str(error)) from error
        return
    if assignment_rhs_if_schema is not None:
        assignment_module = _assignment_rhs_if_projection_module()
        try:
            assignment_module.validate_profile_tuple(
                selector=assignment_rhs_if_schema,
                profile=profile,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                other_selectors={
                    "is_a_predicate_schema": is_a_predicate_schema,
                    "ternary_expression_schema": ternary_expression_schema,
                    "empty_typed_hash_schema": empty_typed_hash_schema,
                    "empty_typed_array_schema": empty_typed_array_schema,
                    "property_schema": property_schema,
                    "nominal_constant_schema": nominal_constant_schema,
                    "union_type_schema": union_type_schema,
                    "method_ivar_assignment_schema": method_ivar_assignment_schema,
                    "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                    "index_read_schema": index_read_schema,
                    "visibility_receiver_method_schema": visibility_receiver_method_schema,
                    "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                    "block_parameter_schema": block_parameter_schema,
                    "block_ast_schema": block_ast_schema,
                    "index_write_schema": index_write_schema,
                    "case_schema": case_schema,
                    "case_control_schema": case_control_schema,
                    "shorthand_block_schema": shorthand_block_schema,
                    "source_root_require_prefix_schema": source_root_require_prefix_schema,
                    "nominal_if_else_schema": nominal_if_else_schema,
                    "elsif_chain_schema": elsif_chain_schema,
                    "nominal_unless_else_schema": nominal_unless_else_schema,
                    "unary_not_schema": unary_not_schema,
                    "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                    "floor_division_schema": floor_division_schema,
                },
            )
        except assignment_module.AssignmentRhsIfProjectionError as error:
            raise ProjectionError(str(error)) from error
        return
    if elsif_chain_schema is not None:
        chain_module = _elsif_chain_projection_module()
        try:
            chain_module.validate_profile_tuple(
                selector=elsif_chain_schema,
                profile=profile,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                block_parameter_schema=block_parameter_schema,
                block_ast_schema=block_ast_schema,
                unary_not_schema=unary_not_schema,
                other_selectors={
                    "is_a_predicate_schema": is_a_predicate_schema,
                    "ternary_expression_schema": ternary_expression_schema,
                    "empty_typed_hash_schema": empty_typed_hash_schema,
                    "empty_typed_array_schema": empty_typed_array_schema,
                    "property_schema": property_schema,
                    "nominal_constant_schema": nominal_constant_schema,
                    "union_type_schema": union_type_schema,
                    "method_ivar_assignment_schema": method_ivar_assignment_schema,
                    "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                    "index_read_schema": index_read_schema,
                    "visibility_receiver_method_schema": visibility_receiver_method_schema,
                    "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                    "index_write_schema": index_write_schema,
                    "case_schema": case_schema,
                    "case_control_schema": case_control_schema,
                    "shorthand_block_schema": shorthand_block_schema,
                    "source_root_require_prefix_schema": source_root_require_prefix_schema,
                    "nominal_if_else_schema": nominal_if_else_schema,
                    "nominal_unless_else_schema": nominal_unless_else_schema,
                    "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                },
            )
        except chain_module.IfChainProjectionError as error:
            raise ProjectionError(str(error)) from error
        return
    if ternary_expression_schema is not None or profile == _TERNARY_EXPRESSION_PROFILE:
        _validate_ternary_expression_profile(
            profile=profile,
            ternary_expression_schema=ternary_expression_schema,
            is_a_predicate_schema=is_a_predicate_schema,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            union_type_schema=union_type_schema,
            unary_not_schema=unary_not_schema,
            selectors={
                "ternary_expression_schema": ternary_expression_schema,
                "is_a_predicate_schema": is_a_predicate_schema,
                "def_field_schema": def_field_schema,
                "ast_field_schema": ast_field_schema,
                "union_type_schema": union_type_schema,
                "unary_not_schema": unary_not_schema,
                "empty_typed_hash_schema": empty_typed_hash_schema,
                "empty_typed_array_schema": empty_typed_array_schema,
                "property_schema": property_schema,
                "nominal_constant_schema": nominal_constant_schema,
                "method_ivar_assignment_schema": method_ivar_assignment_schema,
                "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                "index_read_schema": index_read_schema,
                "visibility_receiver_method_schema": visibility_receiver_method_schema,
                "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                "block_parameter_schema": block_parameter_schema,
                "block_ast_schema": block_ast_schema,
                "index_write_schema": index_write_schema,
                "case_schema": case_schema,
                "case_control_schema": case_control_schema,
                "shorthand_block_schema": shorthand_block_schema,
                "source_root_require_prefix_schema": source_root_require_prefix_schema,
                "nominal_if_else_schema": nominal_if_else_schema,
                "nominal_unless_else_schema": nominal_unless_else_schema,
                "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
            },
        )
        return
    if is_a_predicate_schema is not None or profile == _IS_A_PREDICATE_PROFILE:
        _validate_is_a_predicate_profile(
            profile=profile,
            is_a_predicate_schema=is_a_predicate_schema,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            union_type_schema=union_type_schema,
            unary_not_schema=unary_not_schema,
            selectors={
                "is_a_predicate_schema": is_a_predicate_schema,
                "def_field_schema": def_field_schema,
                "ast_field_schema": ast_field_schema,
                "union_type_schema": union_type_schema,
                "unary_not_schema": unary_not_schema,
                "case_schema": case_schema,
                "case_control_schema": case_control_schema,
                "property_schema": property_schema,
                "nominal_constant_schema": nominal_constant_schema,
                "index_read_schema": index_read_schema,
                "visibility_receiver_method_schema": visibility_receiver_method_schema,
                "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                "shorthand_block_schema": shorthand_block_schema,
                "block_parameter_schema": block_parameter_schema,
                "block_ast_schema": block_ast_schema,
                "index_write_schema": index_write_schema,
                "source_root_require_prefix_schema": source_root_require_prefix_schema,
                "nominal_if_else_schema": nominal_if_else_schema,
                "nominal_unless_else_schema": nominal_unless_else_schema,
                "empty_typed_hash_schema": empty_typed_hash_schema,
                "empty_typed_array_schema": empty_typed_array_schema,
                "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                "method_ivar_assignment_schema": method_ivar_assignment_schema,
            },
        )
        return
    if empty_typed_array_schema is not None or profile in {
        _EMPTY_TYPED_ARRAY_PROFILE, _EMPTY_TYPED_ARRAY_CONSUMER_PROFILE,
    }:
        _validate_empty_typed_array_profile(
            profile=profile,
            empty_typed_array_schema=empty_typed_array_schema,
            empty_typed_hash_schema=empty_typed_hash_schema,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            selectors={
                "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                "union_type_schema": union_type_schema,
                "method_ivar_assignment_schema": method_ivar_assignment_schema,
                "case_schema": case_schema,
                "case_control_schema": case_control_schema,
                "property_schema": property_schema,
                "nominal_constant_schema": nominal_constant_schema,
                "index_read_schema": index_read_schema,
                "visibility_receiver_method_schema": visibility_receiver_method_schema,
                "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                "block_parameter_schema": block_parameter_schema,
                "block_ast_schema": block_ast_schema,
                "index_write_schema": index_write_schema,
                "source_root_require_prefix_schema": source_root_require_prefix_schema,
                "nominal_if_else_schema": nominal_if_else_schema,
                "nominal_unless_else_schema": nominal_unless_else_schema,
                "unary_not_schema": unary_not_schema,
                "shorthand_block_schema": shorthand_block_schema,
            },
        )
        return
    if empty_typed_hash_schema is not None or profile == _EMPTY_TYPED_HASH_PROFILE:
        _validate_empty_typed_hash_profile(
            profile=profile,
            empty_typed_hash_schema=empty_typed_hash_schema,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            selectors={
                "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                "union_type_schema": union_type_schema,
                "method_ivar_assignment_schema": method_ivar_assignment_schema,
                "case_schema": case_schema,
                "case_control_schema": case_control_schema,
                "property_schema": property_schema,
                "nominal_constant_schema": nominal_constant_schema,
                "index_read_schema": index_read_schema,
                "visibility_receiver_method_schema": visibility_receiver_method_schema,
                "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                "block_parameter_schema": block_parameter_schema,
                "block_ast_schema": block_ast_schema,
                "index_write_schema": index_write_schema,
                "source_root_require_prefix_schema": source_root_require_prefix_schema,
                "nominal_if_else_schema": nominal_if_else_schema,
                "nominal_unless_else_schema": nominal_unless_else_schema,
                "unary_not_schema": unary_not_schema,
                "shorthand_block_schema": shorthand_block_schema,
            },
        )
        return
    if _is_exact_source_span_case_visibility_method_composition(
        profile=profile,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        visibility_receiver_method_schema=visibility_receiver_method_schema,
        case_schema=case_schema,
        return_while_mode=None,
        other_selectors=_case_visibility_other_schema_selectors(locals()),
    ):
        return
    if _validate_visibility_multiline_signature_schema(
        profile=profile,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        visibility_multiline_signature_schema=visibility_multiline_signature_schema,
        union_type_schema=union_type_schema,
        method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
        case_schema=case_schema,
        case_control_schema=case_control_schema,
        property_schema=property_schema,
        nominal_constant_schema=nominal_constant_schema,
        method_ivar_assignment_schema=method_ivar_assignment_schema,
        index_read_schema=index_read_schema,
        visibility_receiver_method_schema=visibility_receiver_method_schema,
        visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
        shorthand_block_schema=shorthand_block_schema,
        block_parameter_schema=block_parameter_schema,
        block_ast_schema=block_ast_schema,
        index_write_schema=index_write_schema,
        source_root_require_prefix_schema=source_root_require_prefix_schema,
        nominal_if_else_schema=nominal_if_else_schema,
        unary_not_schema=unary_not_schema,
    ):
        return
    # The legacy block schema alias is normalized below for old profiles. The
    # indexed-write tuple is intentionally stricter: its caller must state the
    # generic AST vocabulary and authored-block capability independently.
    _validate_index_write_schema_tuple(
        profile=profile,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        property_schema=property_schema,
        nominal_constant_schema=nominal_constant_schema,
        union_type_schema=union_type_schema,
        method_ivar_assignment_schema=method_ivar_assignment_schema,
        method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
        index_read_schema=index_read_schema,
        visibility_receiver_method_schema=visibility_receiver_method_schema,
        visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
        block_parameter_schema=block_parameter_schema,
        case_schema=case_schema,
        case_control_schema=case_control_schema,
        shorthand_block_schema=shorthand_block_schema,
        index_write_schema=index_write_schema,
    )
    _validate_unary_not_schema(
        profile=profile,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        property_schema=property_schema,
        nominal_constant_schema=nominal_constant_schema,
        union_type_schema=union_type_schema,
        method_ivar_assignment_schema=method_ivar_assignment_schema,
        method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
        index_read_schema=index_read_schema,
        visibility_receiver_method_schema=visibility_receiver_method_schema,
        visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
        block_parameter_schema=block_parameter_schema,
        index_write_schema=index_write_schema,
        case_schema=case_schema,
        case_control_schema=case_control_schema,
        shorthand_block_schema=shorthand_block_schema,
        source_root_require_prefix_schema=source_root_require_prefix_schema,
        nominal_if_else_schema=nominal_if_else_schema,
        unary_not_schema=unary_not_schema,
    )
    _validate_block_ast_schema(
        profile=profile,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        block_parameter_schema=block_parameter_schema,
        block_ast_schema=block_ast_schema,
        unary_not_schema=unary_not_schema,
        property_schema=property_schema,
        nominal_constant_schema=nominal_constant_schema,
        union_type_schema=union_type_schema,
        method_ivar_assignment_schema=method_ivar_assignment_schema,
        method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
        index_read_schema=index_read_schema,
        visibility_receiver_method_schema=visibility_receiver_method_schema,
        visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
        index_write_schema=index_write_schema,
        case_schema=case_schema,
        case_control_schema=case_control_schema,
        shorthand_block_schema=shorthand_block_schema,
        source_root_require_prefix_schema=source_root_require_prefix_schema,
        nominal_if_else_schema=nominal_if_else_schema,
        other_selectors=_unrelated_schema_selectors(locals()),
    )
    if _validate_source_root_require_prefix_schema(
        profile=profile,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        property_schema=property_schema,
        nominal_constant_schema=nominal_constant_schema,
        union_type_schema=union_type_schema,
        method_ivar_assignment_schema=method_ivar_assignment_schema,
        method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
        index_read_schema=index_read_schema,
        visibility_receiver_method_schema=visibility_receiver_method_schema,
        visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
        block_parameter_schema=block_parameter_schema,
        index_write_schema=index_write_schema,
        case_schema=case_schema,
        case_control_schema=case_control_schema,
        shorthand_block_schema=shorthand_block_schema,
        source_root_require_prefix_schema=source_root_require_prefix_schema,
        nominal_if_else_schema=nominal_if_else_schema,
        unary_not_schema=unary_not_schema,
    ):
        # Validate before legacy block-schema alias normalization so an alias
        # cannot silently become part of this exact new selector tuple.
        return
    ast_field_schema, block_parameter_schema = _normalize_block_parameter_schema(
        ast_field_schema, block_parameter_schema,
    )
    if nominal_constant_schema not in {None, "nominal-constant-v1"}:
        raise ProjectionError(f"unknown nominal constant projection schema: {nominal_constant_schema}")
    if union_type_schema not in {None, "union-type-v1"}:
        raise ProjectionError(f"unknown union type projection schema: {union_type_schema}")
    if method_ivar_assignment_schema not in {None, "method-ivar-assignment-v1"}:
        raise ProjectionError(
            f"unknown method instance-variable assignment projection schema: {method_ivar_assignment_schema}"
        )
    if method_ivar_generic_parameter_schema not in {None, "method-ivar-generic-parameter-v1"}:
        raise ProjectionError(
            "unknown method instance-variable Generic parameter projection schema: "
            f"{method_ivar_generic_parameter_schema}"
        )
    if index_read_schema not in {None, "index-read-v1"}:
        raise ProjectionError(f"unknown index-read projection schema: {index_read_schema}")
    if visibility_receiver_method_schema not in {None, "visibility-receiver-method-v1"}:
        raise ProjectionError(
            "unknown visibility receiver method projection schema: "
            f"{visibility_receiver_method_schema}"
        )
    if visibility_receiver_class_variable_schema not in {None, "visibility-receiver-class-variable-v1"}:
        raise ProjectionError(
            "unknown visibility receiver ClassVariable projection schema: "
            f"{visibility_receiver_class_variable_schema}"
        )
    _validate_index_write_schema_tuple(
        profile=profile,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        property_schema=property_schema,
        nominal_constant_schema=nominal_constant_schema,
        union_type_schema=union_type_schema,
        method_ivar_assignment_schema=method_ivar_assignment_schema,
        method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
        index_read_schema=index_read_schema,
        visibility_receiver_method_schema=visibility_receiver_method_schema,
        visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
        block_parameter_schema=block_parameter_schema,
        case_schema=case_schema,
        case_control_schema=case_control_schema,
        shorthand_block_schema=shorthand_block_schema,
        index_write_schema=index_write_schema,
    )
    exact_visibility_composition = _is_exact_source_span_block_visibility_method_composition(
        profile=profile,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        block_parameter_schema=block_parameter_schema,
        block_ast_schema=block_ast_schema,
        visibility_receiver_method_schema=visibility_receiver_method_schema,
        unary_not_schema=unary_not_schema,
        other_selectors=_unrelated_schema_selectors(locals()),
    )
    if block_parameter_schema is not None:
        if (
            profile != "source-span"
            or property_schema is not None
            or nominal_constant_schema is not None
            or union_type_schema is not None
            or method_ivar_assignment_schema is not None
            or method_ivar_generic_parameter_schema is not None
            or index_read_schema is not None
            or (
                visibility_receiver_method_schema is not None
                and not exact_visibility_composition
            )
            or visibility_receiver_class_variable_schema is not None
            or def_field_schema != "call-block-full-ast-v1"
            or ast_field_schema != "generic-types-v2"
        ):
            raise ProjectionError(
                "call-block-params-v1 requires source-span with call-block-full-ast-v1 Def and "
                "generic-types-v2 AST schemas without other owner selectors"
            )
        return
    if visibility_receiver_class_variable_schema is not None:
        if (
            profile != "visibility-receiver-class-variable-full-ast-v1"
            or visibility_receiver_method_schema is not None
            or property_schema is not None
            or nominal_constant_schema is not None
            or union_type_schema is not None
            or method_ivar_assignment_schema is not None
            or method_ivar_generic_parameter_schema is not None
            or index_read_schema is not None
            or def_field_schema != "call-block-full-ast-v1"
            or ast_field_schema != "generic-types-v2"
        ):
            raise ProjectionError(
                "visibility-receiver-class-variable-v1 requires its isolated full-AST fixture profile, "
                "call-block-full-ast-v1 Def, and generic-types-v2 AST schemas"
            )
        return
    if profile == "visibility-receiver-class-variable-full-ast-v1":
        raise ProjectionError(
            "visibility-receiver-class-variable-full-ast-v1 fixture requires explicit "
            "visibility-receiver-class-variable-v1 selector"
        )
    if visibility_receiver_method_schema is not None:
        if (
            profile != "visibility-receiver-method-full-ast-v1"
            or property_schema is not None
            or nominal_constant_schema is not None
            or union_type_schema is not None
            or method_ivar_assignment_schema is not None
            or method_ivar_generic_parameter_schema is not None
            or index_read_schema is not None
            or def_field_schema != "call-block-full-ast-v1"
            or ast_field_schema != "generic-types-v2"
        ):
            raise ProjectionError(
                "visibility-receiver-method-v1 requires its isolated full-AST fixture profile, "
                "call-block-full-ast-v1 Def, and generic-types-v2 AST schemas"
            )
        return
    if profile == "visibility-receiver-method-full-ast-v1":
        raise ProjectionError(
            "visibility-receiver-method-full-ast-v1 fixture requires explicit "
            "visibility-receiver-method-v1 selector"
        )
    if index_read_schema is not None:
        if (
            profile != "source-span"
            or property_schema is not None
            or nominal_constant_schema is not None
            or union_type_schema is not None
            or method_ivar_assignment_schema is not None
            or method_ivar_generic_parameter_schema is not None
            or def_field_schema != "shared-types-v1"
            or ast_field_schema != "generic-types-v2"
        ):
            raise ProjectionError(
                "index-read-v1 requires source-span with shared-types-v1 Def and "
                "generic-types-v2 AST schemas without other owner selectors"
            )
        return
    if method_ivar_generic_parameter_schema is not None:
        if (
            profile != "source-span"
            or property_schema is not None
            or nominal_constant_schema is not None
            or union_type_schema is not None
            or method_ivar_assignment_schema is not None
            or def_field_schema != "call-block-full-ast-v1"
            or ast_field_schema != "generic-types-v2"
        ):
            raise ProjectionError(
                "method-ivar-generic-parameter-v1 requires source-span with "
                "call-block-full-ast-v1 Def and generic-types-v2 AST schemas "
                "without other owner selectors"
            )
        return
    if profile == "source-span":
        if method_ivar_assignment_schema is not None:
            if (property_schema is not None or nominal_constant_schema is not None or union_type_schema is not None or
                    def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2"):
                raise ProjectionError(
                    "method-ivar-assignment-v1 requires call-block-full-ast-v1 Def and generic-types-v2 AST "
                    "selectors without other owner extensions"
                )
            return
        if nominal_constant_schema is not None or union_type_schema is not None:
            if union_type_schema is not None:
                raise ProjectionError("union-type-v1 requires union-type-full-ast-v1 fixture profile")
            raise ProjectionError("nominal-constant-v1 requires nominal-constant-full-ast-v1 fixture profile")
        return
    if profile == "union-type-full-ast-v1":
        if union_type_schema != "union-type-v1":
            raise ProjectionError(
                "union-type-full-ast-v1 fixture requires explicit union-type-v1 selector"
            )
        if (property_schema is not None or nominal_constant_schema is not None or
                method_ivar_assignment_schema is not None or method_ivar_generic_parameter_schema is not None):
            raise ProjectionError("union-type-full-ast-v1 fixture does not combine other owner selectors")
        if def_field_schema != "shared-types-v1" or ast_field_schema != "generic-types-v2":
            raise ProjectionError(
                "union-type-full-ast-v1 fixture requires shared-types-v1 Def and generic-types-v2 AST selectors"
            )
        return
    if profile == "nominal-constant-full-ast-v1":
        if (union_type_schema is not None or method_ivar_assignment_schema is not None or
                method_ivar_generic_parameter_schema is not None):
            raise ProjectionError("nominal constant fixture profile does not admit the union type selector")
        if nominal_constant_schema != "nominal-constant-v1":
            raise ProjectionError(
                "nominal-constant-full-ast-v1 fixture requires explicit nominal-constant-v1 selector"
            )
        if (property_schema != "property-nominal-v1" or
                def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2"):
            raise ProjectionError(
                "nominal-constant-full-ast-v1 fixture requires nominal-constant-v1 with "
                "property-nominal-v1, call-block-full-ast-v1 Def, and generic-types-v2 AST selectors"
            )
        return
    if profile != "property-nominal-full-ast-v1":
        raise ProjectionError(f"unsupported SourceSpan pin fixture profile: {profile!r}")
    if union_type_schema is not None:
        raise ProjectionError("Property fixture profile does not admit the union type selector")
    if method_ivar_assignment_schema is not None:
        raise ProjectionError("Property fixture profile does not admit the method-ivar assignment selector")
    if method_ivar_generic_parameter_schema is not None:
        raise ProjectionError("Property fixture profile does not admit the method-ivar Generic parameter selector")
    if nominal_constant_schema is not None:
        raise ProjectionError("Property fixture profile does not admit the nominal constant selector")
    if property_schema not in {None, "property-nominal-v1"}:
        raise ProjectionError(f"unknown Property projection schema: {property_schema}")
    if property_schema is None:
        raise ProjectionError(
            "property-nominal-full-ast-v1 fixture requires explicit property-nominal-v1 selector"
        )
    if def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2":
        raise ProjectionError(
            "property-nominal-full-ast-v1 fixture requires property-nominal-v1 with "
            "call-block-full-ast-v1 Def and generic-types-v2 AST selectors"
        )


def _project_call_with_block(
    projector: Any,
    raw: dict[str, Any],
    context: str,
    *,
    postfix_parent: dict[str, Any] | None = None,
    receiver_brace_fact: Any | None = None,
) -> Projected:
    """Load the optional, focused helper only when this syntax kind is used."""
    module_name = "_adamas_source_span_block_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_block_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the call-block source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    try:
        return module.project_call_with_block(
            projector, raw, context, postfix_parent=postfix_parent,
            receiver_brace_fact=receiver_brace_fact,
        )
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _pin_location_compat_module() -> Any:
    """Load the narrowly scoped, source-authenticated Pin location replay."""
    module_name = "_adamas_pin_location_compat"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("pin_location_compat.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the Pin location compatibility helper")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        spec.loader.exec_module(module)
    return module


def _project_index_read(projector: Any, raw: dict[str, Any], context: str) -> Projected:
    """Load the exact bracket-read projector only under its explicit selector."""
    module_name = "_adamas_source_span_index_read_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_index_read_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the index-read source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    try:
        return module.project_index_read(projector, raw, context)
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _build_index_write_projection_plan(source: bytes, root: dict[str, Any], projector: Any) -> Any:
    """Derive complete-tree statement ownership only for the indexed-write selector."""
    module_name = "_adamas_source_span_index_write_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_index_write_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the index-write source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    try:
        return module.build_projection_plan(source, root, projector)
    except module.IndexWriteProjectionError as error:
        raise ProjectionError(str(error)) from error


def _project_index_write(projector: Any, raw: dict[str, Any], context: str) -> Projected:
    """Project only a Call proven as a complete indexed-write statement."""
    module_name = "_adamas_source_span_index_write_projection"
    module = sys.modules.get(module_name)
    if module is None:
        raise ProjectionError("IndexWrite projection owner proof was not initialized from the complete tree")
    try:
        return module.project_index_write(projector, raw, context)
    except module.IndexWriteProjectionError as error:
        raise ProjectionError(str(error)) from error


def _project_visible_receiver_method(projector: Any, raw: dict[str, Any], context: str) -> Projected:
    """Load the direct nominal visibility/self-method projector on demand."""
    module_name = "_adamas_source_span_visibility_receiver_method_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("visibility_receiver_method_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the visibility receiver method source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    try:
        return module.project_visible_receiver_method(projector, raw, context)
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _project_visible_receiver_class_variable(projector: Any, raw: dict[str, Any], context: str) -> Projected:
    """Load the distinct direct nominal visibility/self/ClassVariable projector."""
    module_name = "_adamas_source_span_visibility_receiver_method_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("visibility_receiver_method_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the visibility receiver ClassVariable source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    try:
        return module.project_visible_receiver_class_variable(projector, raw, context)
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _project_type_composition(projector: Any, raw: dict[str, Any], context: str) -> Projected:
    """Load the exact Union/Grouped projector only under its owner selector."""
    module_name = "_adamas_source_span_type_composition_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_type_composition_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the type-composition source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    try:
        return module.project_type_composition(projector, raw, context)
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _generic_root_after_nilable_wrappers(projector: Any, raw: dict[str, Any]) -> bool:
    """Recognize only existing outer Nilable wrappers around a Generic root."""
    current = raw
    while projector._child_kind(current) == "NilableType":
        children = projector._children(current)
        if len(children) != 1:
            return False
        current = children[0]
    return projector._child_kind(current) == "GenericType"


def _project_case(projector: Any, raw: dict[str, Any], context: str) -> Projected:
    """Load the Case projector only when its explicit schema is selected."""
    module_name = "_adamas_source_span_case_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_case_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the Case source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    try:
        return module.project_case(projector, raw, context)
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _project_property(projector: Any, raw: dict[str, Any], context: str) -> Projected:
    """Load the Property projector only under its explicit owner schema."""
    module_name = "_adamas_source_span_property_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_property_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the Property source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    try:
        return module.project_property(projector, raw, context)
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _project_visible_property(projector: Any, raw: dict[str, Any], context: str) -> Projected:
    """Load the narrow direct-member visibility wrapper projector."""
    module_name = "_adamas_source_span_property_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_property_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the Property source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    try:
        return module.project_visible_property(projector, raw, context)
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _constant_projection_module() -> Any:
    """Load the narrow nominal constant source-span projector on demand."""
    module_name = "_adamas_source_span_constant_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_constant_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the nominal constant source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    return module


def _project_constant_assignment(projector: Any, raw: dict[str, Any], context: str) -> Projected:
    module = _constant_projection_module()
    try:
        return module.project_constant_assignment(projector, raw, context)
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _project_visible_constant_assignment(projector: Any, raw: dict[str, Any], context: str) -> Projected:
    module = _constant_projection_module()
    try:
        return module.project_visible_constant_assignment(projector, raw, context)
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _project_tuple_constant_module_visibility(projector: Any, raw: dict[str, Any], context: str) -> Projected:
    module = _constant_projection_module()
    try:
        return module.project_tuple_constant_module_visibility(projector, raw, context)
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _case_control_module() -> Any:
    """Load the narrowly scoped Case-control source audit helpers."""
    module_name = "_adamas_source_span_case_control_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_case_control_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the Case-control source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    return module


def _case_control_body_refs(raw: dict[str, Any]) -> set[int]:
    module = _case_control_module()
    try:
        return module.case_body_statement_refs(raw)
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _case_control_has_case_on_then_path(raw: dict[str, Any]) -> bool:
    module = _case_control_module()
    try:
        return module.has_case_on_then_path(raw)
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _validate_case_control(
    projector: Any,
    raw: dict[str, Any],
    kind: str,
    *,
    require_case_gaps: bool,
) -> tuple[dict[str, Any], dict[str, Any]]:
    module = _case_control_module()
    try:
        return module.validate_block_control(
            projector,
            raw,
            kind,
            require_case_gaps=require_case_gaps,
        )
    except module.ProjectionError as error:
        raise ProjectionError(str(error)) from error


def _nominal_if_else_module() -> Any:
    """Load the narrowly scoped nominal If/else source audit helpers."""
    module_name = "_adamas_source_span_nominal_if_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_nominal_if_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the nominal If/else source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    return module


def _validate_nominal_if_else(projector: Any, raw: dict[str, Any]) -> tuple[dict[str, Any], int]:
    module = _nominal_if_else_module()
    try:
        return module.validate_explicit_else(projector, raw)
    except module.NominalIfProjectionError as error:
        raise ProjectionError(str(error)) from error


def _nominal_unless_else_module() -> Any:
    """Load the isolated nominal Unless/else source audit helper."""
    module_name = "_adamas_source_span_nominal_unless_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_nominal_unless_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the nominal Unless/else source-span projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    return module


def _validate_nominal_unless_else(projector: Any, raw: dict[str, Any]) -> tuple[dict[str, Any], int]:
    module = _nominal_unless_else_module()
    try:
        return module.validate_explicit_else(projector, raw)
    except module.NominalUnlessProjectionError as error:
        raise ProjectionError(str(error)) from error


def _visibility_multiline_signature_module() -> Any:
    """Load the isolated visibility-wrapped signature owner projector."""
    module_name = "_adamas_visibility_multiline_signature_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("visibility_multiline_signature_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ProjectionError("cannot load the visibility multiline signature projector")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    return module


def _build_visibility_multiline_signature_plan(projector: Any, root: dict[str, Any]) -> Any:
    module = _visibility_multiline_signature_module()
    try:
        return module.build_visibility_multiline_signature_plan(projector, root)
    except module.VisibilityMultilineSignatureProjectionError as error:
        raise ProjectionError(str(error)) from error


def _validate_visibility_multiline_signature_owner(
    projector: Any, raw: dict[str, Any], context: str, plan: Any,
) -> None:
    module = _visibility_multiline_signature_module()
    try:
        module.validate_visibility_multiline_signature_owner(projector, raw, context, plan)
    except module.VisibilityMultilineSignatureProjectionError as error:
        raise ProjectionError(str(error)) from error


def _authenticate_visibility_multiline_empty_method_body(
    projector: Any, raw: dict[str, Any], context: str,
) -> None:
    plan = projector._visibility_multiline_signature_plan
    if plan is None:
        raise ProjectionError(
            "visibility multiline empty MethodBody point requires its exact active complete-root owner plan"
        )
    module = _visibility_multiline_signature_module()
    try:
        plan.authenticate_empty_method_body(projector, raw, context)
    except module.VisibilityMultilineSignatureProjectionError as error:
        raise ProjectionError(str(error)) from error


@dataclass(frozen=True)
class SourcePosition:
    line: int
    column: int
    byte_offset: int


@dataclass(frozen=True)
class Projected:
    node: dict[str, Any]
    start_byte: int | None
    end_byte: int | None


class PositionMap:
    """Map UTF-8 byte boundaries to Crystal's 1-based scalar coordinates."""

    def __init__(self, source: bytes):
        try:
            text = source.decode("utf-8")
        except UnicodeDecodeError as error:
            raise ProjectionError(f"source is not UTF-8: {error}") from error
        self.source = source
        self._positions: dict[int, SourcePosition] = {}
        self._scalar_starts: list[int] = []
        byte_offset = 0
        line = 1
        column = 1
        for scalar in text:
            self._positions[byte_offset] = SourcePosition(line, column, byte_offset)
            self._scalar_starts.append(byte_offset)
            encoded = scalar.encode("utf-8")
            byte_offset += len(encoded)
            if scalar == "\n":
                line += 1
                column = 1
            else:
                column += 1
        self._positions[len(source)] = SourcePosition(line, column, len(source))

    def at(self, byte_offset: int) -> dict[str, Any]:
        try:
            position = self._positions[byte_offset]
        except KeyError as error:
            raise ProjectionError(f"byte offset {byte_offset} is not a UTF-8 scalar boundary") from error
        return {
            "filename": "<source>",
            "line": position.line,
            "column": position.column,
            "byte_offset": position.byte_offset,
        }

    def end_at(self, start_byte: int, end_byte: int) -> dict[str, Any]:
        if not 0 <= start_byte < end_byte <= len(self.source):
            raise ProjectionError(f"invalid non-empty source span [{start_byte}, {end_byte})")
        # end_location is anchored at the final scalar's start, but the raw
        # candidate range must still end on a valid UTF-8 boundary.
        self.at(end_byte)
        index = bisect_left(self._scalar_starts, end_byte) - 1
        final_scalar = self._scalar_starts[index] if index >= 0 else None
        if final_scalar is None or final_scalar < start_byte:
            raise ProjectionError(f"span [{start_byte}, {end_byte}) has no final scalar")
        return self.at(final_scalar)


def _validate_return_while_pin_control(
    value: dict[str, Any],
    kind: str,
    source: bytes,
    positions: PositionMap,
    plan: Any,
) -> bool:
    """Validate only source/root-authorized ReturnWhile If/Unless Pin fields."""
    location = value.get("location")
    if not isinstance(location, dict) or type(location.get("byte_offset")) is not int:
        return False
    start = location["byte_offset"]
    fact = plan.control_fact_for_start(kind, start)
    chain_fact = plan.chain_fact_for_start(start) if kind == "If" else None
    if fact is None and chain_fact is None:
        return False
    if fact is not None and fact.kind != kind:
        raise ProjectionError("ReturnWhile Pin control kind differs from its exact candidate fact")
    if chain_fact is not None and chain_fact.kind != kind:
        raise ProjectionError("ReturnWhile Pin If-chain kind differs from its exact candidate fact")
    if fact is not None and fact.chain_member != (chain_fact is not None):
        raise ProjectionError("ReturnWhile control and sealed If-chain membership facts disagree")

    selected = fact if fact is not None else chain_fact
    assert selected is not None
    end = selected.end_byte
    if location != positions.at(start) or value.get("end_location") != positions.end_at(start, end):
        raise ProjectionError("ReturnWhile Pin control span differs from its exact source-owned candidate node")

    if chain_fact is not None:
        marker = chain_fact.else_location
        if chain_fact.linked_node_index is not None:
            marker_token = b"elsif"
        elif chain_fact.explicit_else:
            marker_token = b"else"
        else:
            marker_token = None
        if fact is not None:
            if fact.else_byte != marker or fact.else_token != (
                None if marker_token is None else marker_token.decode("ascii")
            ):
                raise ProjectionError("ReturnWhile control else fact differs from its sealed If-chain member")
    else:
        marker = fact.else_byte
        marker_token = None if fact.else_token is None else fact.else_token.encode("ascii")

    fields = value.get("fields")
    expected_fields = {"else_location"}
    if kind == "If":
        expected_fields.add("ternary")
    if not isinstance(fields, dict) or set(fields) != expected_fields:
        raise ProjectionError(f"ReturnWhile Pin {kind} fields differ from the exact source-bound schema")
    if kind == "If" and fields.get("ternary") is not False:
        raise ProjectionError("ReturnWhile Pin If ternary field must be false")

    expected_location = None
    if marker is not None:
        validator = (
            _nominal_if_else_module().validate_pin_else_location
            if kind == "If"
            else _nominal_unless_else_module().validate_pin_else_location
        )
        if (
            marker_token not in {b"else", b"elsif"}
            or not validator(fields.get("else_location"))
            or marker + len(marker_token) > len(source)
            or source[marker:marker + len(marker_token)] != marker_token
        ):
            raise ProjectionError("ReturnWhile Pin else_location is not the authorized source keyword")
        expected_location = positions.at(marker)
    if fields.get("else_location") != expected_location:
        raise ProjectionError("ReturnWhile Pin else_location differs from its exact authorized source offset")
    return True


class SourceSpanProjector:
    """Project one Complete candidate raw tree into the pinned AST schema."""

    _DEF_BASE_FIELDS = frozenset({
        "name", "calls_super", "calls_initialize", "calls_previous_def", "has_receiver",
        "visibility", "macro_def", "abstract", "uses_block_arg", "assigns_special_var",
        "block_arity", "splat_index",
    })
    _DEF_FIELD_SCHEMAS = {
        "legacy-v1": _DEF_BASE_FIELDS | {"free_vars"},
        "shared-types-v1": _DEF_BASE_FIELDS,
        "call-block-full-ast-v1": _DEF_BASE_FIELDS | {"has_doc", "has_free_vars"},
    }
    _FULL_AST_SCHEMAS = frozenset({"call-block-full-ast-v1", "generic-types-v2"})
    _AST_FIELD_SCHEMAS = frozenset({
        "legacy-v1", "shared-types-v1", "call-block-full-ast-v1", "generic-types-v1", "generic-types-v2",
    })

    _AND_OPERAND_KINDS = frozenset({
        "Expressions", "ExpressionsParen", "NumberLiteral", "BoolLiteral", "Var", "Path", "Call", "Assign",
        "OpAssign", "ClassVariable", "If", "While", "StringLiteral", "Require", "InstanceVariable", "ReadInstanceVar",
        "Unless", "Or", "Return", "And", "NilLiteral", "NilPredicate", "NilableCast", "Not",
    })
    _BINARY_OPERATOR_NAMES = frozenset({
        "+", "-", "*", "/", "%", "**", "==", "!=", "<", "<=", ">", ">=", "===", "=~", "!~",
        "<<", ">>", "&", "|", "^", "&&", "||",
    })

    def __init__(
        self,
        source: bytes,
        *,
        def_field_schema: str = "legacy-v1",
        ast_field_schema: str = "legacy-v1",
        case_schema: str | None = None,
        case_control_schema: str | None = None,
        property_schema: str | None = None,
        nominal_constant_schema: str | None = None,
        union_type_schema: str | None = None,
        method_ivar_assignment_schema: str | None = None,
        method_ivar_generic_parameter_schema: str | None = None,
        index_read_schema: str | None = None,
        visibility_receiver_method_schema: str | None = None,
        visibility_receiver_class_variable_schema: str | None = None,
        shorthand_block_schema: str | None = None,
        block_parameter_schema: str | None = None,
        block_ast_schema: str | None = None,
        index_write_schema: str | None = None,
        source_root_require_prefix_schema: str | None = None,
        nominal_if_else_schema: str | None = None,
        elsif_chain_schema: str | None = None,
        assignment_rhs_if_schema: str | None = None,
        nominal_unless_else_schema: str | None = None,
        unary_not_schema: str | None = None,
        loop_transfer_schema: str | None = None,
        is_a_predicate_schema: str | None = None,
        ternary_expression_schema: str | None = None,
        visibility_multiline_signature_schema: str | None = None,
        empty_typed_hash_schema: str | None = None,
        empty_typed_array_schema: str | None = None,
        raw_char_literal_schema: str | None = None,
        method_keyword_separator_schema: str | None = None,
        floor_division_schema: str | None = None,
        named_call_arguments_schema: str | None = None,
        function_control_flow_schema: str | None = None,
        implicit_method_call_block_schema: str | None = None,
        tuple_literal_schema: str | None = None,
        generic_value_schema: str | None = None,
        return_while_mode: str | None = None,
        profile: str = "source-span",
    ):
        if def_field_schema not in self._DEF_FIELD_SCHEMAS:
            raise ProjectionError(f"unknown Def field schema: {def_field_schema}")
        requested_tuple_selector = tuple_literal_schema
        tuple_selector_values = locals().copy()
        requested_generic_value_selector = generic_value_schema
        generic_value_module = _generic_value_projection_module()
        try:
            generic_value_enabled = generic_value_module.validate_selector(
                requested_generic_value_selector,
                profile=profile,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                other_selectors={
                    name: value
                    for name, value in tuple_selector_values.items()
                    if (name.endswith("_schema") or name == "return_while_mode")
                    and name not in {
                        "generic_value_schema",
                        "def_field_schema",
                        "ast_field_schema",
                    }
                },
            )
        except generic_value_module.GenericValueProjectionError as error:
            raise ProjectionError(str(error)) from error
        # The selector owns one closed full-AST tuple. Keep it out of the
        # older component validators, which intentionally reject composition.
        generic_value_schema = None
        tuple_module = _tuple_literal_projection_module()
        try:
            tuple_literal_enabled = tuple_module.validate_selector(
                requested_tuple_selector,
                profile=profile,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                property_schema=property_schema,
                nominal_constant_schema=nominal_constant_schema,
                other_selectors={
                    name: value
                    for name, value in tuple_selector_values.items()
                    if (name.endswith("_schema") or name == "return_while_mode")
                    and name not in {
                        "tuple_literal_schema",
                        "def_field_schema",
                        "ast_field_schema",
                        "property_schema",
                        "nominal_constant_schema",
                    }
                },
            )
        except tuple_module.TupleLiteralProjectionError as error:
            raise ProjectionError(str(error)) from error
        # Keep the selector out of the older, deliberately closed component
        # selector tuples below. Its exact route was checked above.
        tuple_literal_schema = None
        constructor_values = locals()
        case_visibility_enabled = _is_exact_source_span_case_visibility_method_composition(
            profile=profile,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            visibility_receiver_method_schema=visibility_receiver_method_schema,
            case_schema=case_schema,
            return_while_mode=return_while_mode,
            other_selectors=_case_visibility_other_schema_selectors(constructor_values),
        )
        return_while_module = _return_while_projection_module()
        try:
            return_while_enabled = return_while_module.validate_profile(
                return_while_mode,
                profile,
                def_field_schema,
                ast_field_schema,
                {
                    name: value
                    for name, value in constructor_values.items()
                    if name.endswith("_schema")
                    and name not in {"def_field_schema", "ast_field_schema"}
                },
            )
        except return_while_module.ReturnWhileProjectionError as error:
            raise ProjectionError(str(error)) from error
        implicit_method_call_block_module = _implicit_method_call_block_projection_module()
        try:
            implicit_method_call_block_enabled = implicit_method_call_block_module.validate_profile(
                implicit_method_call_block_schema,
                profile,
                def_field_schema,
                ast_field_schema,
                block_parameter_schema,
                block_ast_schema,
                visibility_receiver_method_schema,
                function_control_flow_schema,
                {
                    name: value
                    for name, value in constructor_values.items()
                    if name.endswith("_schema")
                    and name not in {
                        "implicit_method_call_block_schema",
                        "function_control_flow_schema",
                        "def_field_schema",
                        "ast_field_schema",
                        "block_parameter_schema",
                        "block_ast_schema",
                        "visibility_receiver_method_schema",
                    }
                },
            )
        except implicit_method_call_block_module.ImplicitMethodCallBlockProjectionError as error:
            raise ProjectionError(str(error)) from error
        requested_implicit_method_call_block_schema = implicit_method_call_block_schema
        function_control_flow_module = _function_control_flow_projection_module()
        try:
            function_control_flow_enabled = function_control_flow_module.validate_function_control_flow_profile(
                function_control_flow_schema,
                profile,
                def_field_schema,
                ast_field_schema,
                block_parameter_schema,
                block_ast_schema,
                visibility_receiver_method_schema,
                {
                    name: value
                    for name, value in constructor_values.items()
                    if name.endswith("_schema")
                    and name not in {
                        "function_control_flow_schema",
                        "implicit_method_call_block_schema",
                        "def_field_schema",
                        "ast_field_schema",
                        "block_parameter_schema",
                        "block_ast_schema",
                        "visibility_receiver_method_schema",
                    }
                },
            )
        except function_control_flow_module.FunctionControlFlowProjectionError as error:
            raise ProjectionError(str(error)) from error
        requested_function_control_flow_schema = function_control_flow_schema
        # The successor tuple has been validated as a whole. Existing component
        # validators below keep seeing their original, closed selector surface;
        # only this constructor's exact successor route may compose them.
        function_control_flow_schema = None
        implicit_method_call_block_schema = None
        # These legacy component validators read a snapshot of constructor
        # kwargs rather than this normalized local. Keep that snapshot closed
        # too, but only after the exact successor tuple above has passed.
        legacy_constructor_values = {
            **constructor_values,
            "function_control_flow_schema": None,
            "implicit_method_call_block_schema": None,
        }
        named_calls = _named_call_arguments_projection_module()
        try:
            named_call_arguments_enabled = named_calls.validate_legacy_named_call_arguments_selector(
                named_call_arguments_schema,
                profile=profile,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                other_selectors={
                    name: value
                    for name, value in constructor_values.items()
                    if name.endswith("_schema")
                    and name not in {
                        "named_call_arguments_schema",
                        "function_control_flow_schema",
                        "implicit_method_call_block_schema",
                        "def_field_schema",
                        "ast_field_schema",
                    }
                },
            )
        except named_calls.NamedCallProjectionError as error:
            raise ProjectionError(str(error)) from error
        _validate_floor_division_schema_tuple(
            profile=profile,
            floor_division_schema=floor_division_schema,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
        )
        if assignment_rhs_if_schema is not None:
            assignment_module = _assignment_rhs_if_projection_module()
            try:
                assignment_enabled = assignment_module.validate_profile_tuple(
                    selector=assignment_rhs_if_schema,
                    profile=profile,
                    def_field_schema=def_field_schema,
                    ast_field_schema=ast_field_schema,
                    other_selectors={
                        "case_schema": case_schema,
                        "case_control_schema": case_control_schema,
                        "property_schema": property_schema,
                        "nominal_constant_schema": nominal_constant_schema,
                        "union_type_schema": union_type_schema,
                        "method_ivar_assignment_schema": method_ivar_assignment_schema,
                        "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                        "index_read_schema": index_read_schema,
                        "visibility_receiver_method_schema": visibility_receiver_method_schema,
                        "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                        "shorthand_block_schema": shorthand_block_schema,
                        "block_parameter_schema": block_parameter_schema,
                        "block_ast_schema": block_ast_schema,
                        "index_write_schema": index_write_schema,
                        "source_root_require_prefix_schema": source_root_require_prefix_schema,
                        "nominal_if_else_schema": nominal_if_else_schema,
                        "elsif_chain_schema": elsif_chain_schema,
                        "nominal_unless_else_schema": nominal_unless_else_schema,
                        "unary_not_schema": unary_not_schema,
                        "loop_transfer_schema": loop_transfer_schema,
                        "is_a_predicate_schema": is_a_predicate_schema,
                        "ternary_expression_schema": ternary_expression_schema,
                        "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                        "empty_typed_hash_schema": empty_typed_hash_schema,
                        "empty_typed_array_schema": empty_typed_array_schema,
                        "raw_char_literal_schema": raw_char_literal_schema,
                        "method_keyword_separator_schema": method_keyword_separator_schema,
                        "floor_division_schema": floor_division_schema,
                    },
                )
            except assignment_module.AssignmentRhsIfProjectionError as error:
                raise ProjectionError(str(error)) from error
        else:
            assignment_enabled = False
        _validate_loop_transfer_schema_tuple(
            profile=profile,
            loop_transfer_schema=loop_transfer_schema,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            block_parameter_schema=block_parameter_schema,
            block_ast_schema=block_ast_schema,
            unary_not_schema=unary_not_schema,
            other_selectors={
                "case_schema": case_schema,
                "case_control_schema": case_control_schema,
                "property_schema": property_schema,
                "nominal_constant_schema": nominal_constant_schema,
                "union_type_schema": union_type_schema,
                "method_ivar_assignment_schema": method_ivar_assignment_schema,
                "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                "index_read_schema": index_read_schema,
                "visibility_receiver_method_schema": visibility_receiver_method_schema,
                "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                "shorthand_block_schema": shorthand_block_schema,
                "index_write_schema": index_write_schema,
                "source_root_require_prefix_schema": source_root_require_prefix_schema,
                "nominal_if_else_schema": nominal_if_else_schema,
                "nominal_unless_else_schema": nominal_unless_else_schema,
                "is_a_predicate_schema": is_a_predicate_schema,
                "ternary_expression_schema": ternary_expression_schema,
                "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                "empty_typed_hash_schema": empty_typed_hash_schema,
                "empty_typed_array_schema": empty_typed_array_schema,
                "raw_char_literal_schema": raw_char_literal_schema,
                "method_keyword_separator_schema": method_keyword_separator_schema,
            },
        )
        if elsif_chain_schema is not None:
            chain_module = _elsif_chain_projection_module()
            try:
                self_elsif_chain_enabled = chain_module.validate_profile_tuple(
                    selector=elsif_chain_schema,
                    profile=profile,
                    def_field_schema=def_field_schema,
                    ast_field_schema=ast_field_schema,
                    block_parameter_schema=block_parameter_schema,
                    block_ast_schema=block_ast_schema,
                    unary_not_schema=unary_not_schema,
                    other_selectors={
                        "case_schema": case_schema,
                        "case_control_schema": case_control_schema,
                        "property_schema": property_schema,
                        "nominal_constant_schema": nominal_constant_schema,
                        "union_type_schema": union_type_schema,
                        "method_ivar_assignment_schema": method_ivar_assignment_schema,
                        "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                        "index_read_schema": index_read_schema,
                        "index_write_schema": index_write_schema,
                        "visibility_receiver_method_schema": visibility_receiver_method_schema,
                        "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                        "shorthand_block_schema": shorthand_block_schema,
                        "source_root_require_prefix_schema": source_root_require_prefix_schema,
                        "nominal_if_else_schema": nominal_if_else_schema,
                        "nominal_unless_else_schema": nominal_unless_else_schema,
                        "is_a_predicate_schema": is_a_predicate_schema,
                        "ternary_expression_schema": ternary_expression_schema,
                        "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                        "empty_typed_hash_schema": empty_typed_hash_schema,
                        "empty_typed_array_schema": empty_typed_array_schema,
                        "raw_char_literal_schema": raw_char_literal_schema,
                        "method_keyword_separator_schema": method_keyword_separator_schema,
                        "loop_transfer_schema": loop_transfer_schema,
                        "floor_division_schema": floor_division_schema,
                    },
                )
            except chain_module.IfChainProjectionError as error:
                raise ProjectionError(str(error)) from error
        else:
            self_elsif_chain_enabled = False
        if raw_char_literal_schema is not None:
            raw_char_module = _raw_char_literal_module()
            try:
                raw_char_module.validate_profile_tuple(
                    profile=profile,
                    raw_char_literal_schema=raw_char_literal_schema,
                    def_field_schema=def_field_schema,
                    ast_field_schema=ast_field_schema,
                    other_selectors={
                        "case_schema": case_schema,
                        "case_control_schema": case_control_schema,
                        "property_schema": property_schema,
                        "nominal_constant_schema": nominal_constant_schema,
                        "union_type_schema": union_type_schema,
                        "method_ivar_assignment_schema": method_ivar_assignment_schema,
                        "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                        "index_read_schema": index_read_schema,
                        "visibility_receiver_method_schema": visibility_receiver_method_schema,
                        "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                        "shorthand_block_schema": shorthand_block_schema,
                        "block_parameter_schema": block_parameter_schema,
                        "block_ast_schema": block_ast_schema,
                        "index_write_schema": index_write_schema,
                        "source_root_require_prefix_schema": source_root_require_prefix_schema,
                        "nominal_if_else_schema": nominal_if_else_schema,
                        "nominal_unless_else_schema": nominal_unless_else_schema,
                        "unary_not_schema": unary_not_schema,
                        "is_a_predicate_schema": is_a_predicate_schema,
                        "ternary_expression_schema": ternary_expression_schema,
                        "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                        "empty_typed_hash_schema": empty_typed_hash_schema,
                        "empty_typed_array_schema": empty_typed_array_schema,
                    },
                )
            except raw_char_module.RawCharLiteralProjectionError as error:
                raise ProjectionError(str(error)) from error
        if method_keyword_separator_schema is not None:
            marker_module = _method_keyword_separator_module()
            try:
                marker_module.validate_profile_tuple(
                    profile=profile,
                    method_keyword_separator_schema=method_keyword_separator_schema,
                    def_field_schema=def_field_schema,
                    ast_field_schema=ast_field_schema,
                    method_ivar_assignment_schema=method_ivar_assignment_schema,
                    other_selectors={
                        "case_schema": case_schema,
                        "case_control_schema": case_control_schema,
                        "property_schema": property_schema,
                        "nominal_constant_schema": nominal_constant_schema,
                        "union_type_schema": union_type_schema,
                        "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                        "index_read_schema": index_read_schema,
                        "visibility_receiver_method_schema": visibility_receiver_method_schema,
                        "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                        "shorthand_block_schema": shorthand_block_schema,
                        "block_parameter_schema": block_parameter_schema,
                        "block_ast_schema": block_ast_schema,
                        "index_write_schema": index_write_schema,
                        "source_root_require_prefix_schema": source_root_require_prefix_schema,
                        "nominal_if_else_schema": nominal_if_else_schema,
                        "nominal_unless_else_schema": nominal_unless_else_schema,
                        "unary_not_schema": unary_not_schema,
                        "is_a_predicate_schema": is_a_predicate_schema,
                        "ternary_expression_schema": ternary_expression_schema,
                        "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                        "empty_typed_hash_schema": empty_typed_hash_schema,
                        "empty_typed_array_schema": empty_typed_array_schema,
                        "raw_char_literal_schema": raw_char_literal_schema,
                    },
                )
            except marker_module.MethodKeywordSeparatorProjectionError as error:
                raise ProjectionError(str(error)) from error
        empty_hash_selectors = {
            "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
            "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
            "union_type_schema": union_type_schema,
            "method_ivar_assignment_schema": method_ivar_assignment_schema,
            "case_schema": case_schema,
            "case_control_schema": case_control_schema,
            "property_schema": property_schema,
            "nominal_constant_schema": nominal_constant_schema,
            "index_read_schema": index_read_schema,
            "visibility_receiver_method_schema": visibility_receiver_method_schema,
            "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
            "block_parameter_schema": block_parameter_schema,
            "block_ast_schema": block_ast_schema,
            "index_write_schema": index_write_schema,
            "source_root_require_prefix_schema": source_root_require_prefix_schema,
            "nominal_if_else_schema": nominal_if_else_schema,
            "nominal_unless_else_schema": nominal_unless_else_schema,
            "unary_not_schema": unary_not_schema,
            "shorthand_block_schema": shorthand_block_schema,
        }
        is_a_predicate_route: str | None = None
        ternary_expression_route: str | None = None
        empty_hash_route: str | None = None
        empty_array_route: str | None = None
        if ternary_expression_schema is not None or profile == _TERNARY_EXPRESSION_PROFILE:
            ternary_expression_route = _validate_ternary_expression_profile(
                profile=profile,
                ternary_expression_schema=ternary_expression_schema,
                is_a_predicate_schema=is_a_predicate_schema,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                union_type_schema=union_type_schema,
                unary_not_schema=unary_not_schema,
                selectors={
                    "ternary_expression_schema": ternary_expression_schema,
                    "is_a_predicate_schema": is_a_predicate_schema,
                    "def_field_schema": def_field_schema,
                    "ast_field_schema": ast_field_schema,
                    "union_type_schema": union_type_schema,
                    "unary_not_schema": unary_not_schema,
                    **empty_hash_selectors,
                    "empty_typed_hash_schema": empty_typed_hash_schema,
                    "empty_typed_array_schema": empty_typed_array_schema,
                    "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                    "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                },
            )
            is_a_predicate_route = ternary_expression_route
            visibility_enabled = False
            block_ast_schema_enabled = False
        elif is_a_predicate_schema is not None or profile == _IS_A_PREDICATE_PROFILE:
            is_a_selectors = {
                "is_a_predicate_schema": is_a_predicate_schema,
                "def_field_schema": def_field_schema,
                "ast_field_schema": ast_field_schema,
                "union_type_schema": union_type_schema,
                "unary_not_schema": unary_not_schema,
                "case_schema": case_schema,
                "case_control_schema": case_control_schema,
                "property_schema": property_schema,
                "nominal_constant_schema": nominal_constant_schema,
                "index_read_schema": index_read_schema,
                "visibility_receiver_method_schema": visibility_receiver_method_schema,
                "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                "shorthand_block_schema": shorthand_block_schema,
                "block_parameter_schema": block_parameter_schema,
                "block_ast_schema": block_ast_schema,
                "index_write_schema": index_write_schema,
                "source_root_require_prefix_schema": source_root_require_prefix_schema,
                "nominal_if_else_schema": nominal_if_else_schema,
                "nominal_unless_else_schema": nominal_unless_else_schema,
                "empty_typed_hash_schema": empty_typed_hash_schema,
                "empty_typed_array_schema": empty_typed_array_schema,
                "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                "method_ivar_assignment_schema": method_ivar_assignment_schema,
            }
            is_a_predicate_route = _validate_is_a_predicate_profile(
                profile=profile,
                is_a_predicate_schema=is_a_predicate_schema,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                union_type_schema=union_type_schema,
                unary_not_schema=unary_not_schema,
                selectors=is_a_selectors,
            )
            visibility_enabled = False
            block_ast_schema_enabled = False
        elif empty_typed_array_schema is not None or profile in {
            _EMPTY_TYPED_ARRAY_PROFILE, _EMPTY_TYPED_ARRAY_CONSUMER_PROFILE,
        }:
            empty_array_route = _validate_empty_typed_array_profile(
                profile=profile,
                empty_typed_array_schema=empty_typed_array_schema,
                empty_typed_hash_schema=empty_typed_hash_schema,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                selectors=empty_hash_selectors,
            )
            visibility_enabled = False
            block_ast_schema_enabled = False
        elif empty_typed_hash_schema is not None or profile == _EMPTY_TYPED_HASH_PROFILE:
            empty_hash_route = _validate_empty_typed_hash_profile(
                profile=profile,
                empty_typed_hash_schema=empty_typed_hash_schema,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                selectors=empty_hash_selectors,
            )
            visibility_enabled = False
            block_ast_schema_enabled = False
        else:
            if nominal_unless_else_schema is not None:
                raise ProjectionError(
                    "nominal-unless-else-v1 requires the explicit empty typed-Array consumer profile"
                )
            visibility_enabled = case_visibility_enabled or _validate_visibility_multiline_signature_schema(
                profile=profile,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                visibility_multiline_signature_schema=visibility_multiline_signature_schema,
                union_type_schema=union_type_schema,
                method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
                case_schema=case_schema,
                case_control_schema=case_control_schema,
                property_schema=property_schema,
                nominal_constant_schema=nominal_constant_schema,
                method_ivar_assignment_schema=method_ivar_assignment_schema,
                index_read_schema=index_read_schema,
                visibility_receiver_method_schema=visibility_receiver_method_schema,
                visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
                shorthand_block_schema=shorthand_block_schema,
                block_parameter_schema=block_parameter_schema,
                block_ast_schema=block_ast_schema,
                index_write_schema=index_write_schema,
                source_root_require_prefix_schema=source_root_require_prefix_schema,
                nominal_if_else_schema=nominal_if_else_schema,
                unary_not_schema=unary_not_schema,
            )
        if is_a_predicate_route is not None:
            pass
        elif empty_array_route is not None:
            pass
        elif empty_hash_route is not None:
            pass
        elif visibility_enabled:
            if function_control_flow_enabled:
                block_ast_schema_enabled = _validate_block_ast_schema(
                    profile=profile,
                    def_field_schema=def_field_schema,
                    ast_field_schema=ast_field_schema,
                    block_parameter_schema=block_parameter_schema,
                    block_ast_schema=block_ast_schema,
                    unary_not_schema=unary_not_schema,
                    property_schema=property_schema,
                    nominal_constant_schema=nominal_constant_schema,
                    union_type_schema=union_type_schema,
                    method_ivar_assignment_schema=method_ivar_assignment_schema,
                    method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
                    index_read_schema=index_read_schema,
                    visibility_receiver_method_schema=visibility_receiver_method_schema,
                    visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
                    index_write_schema=index_write_schema,
                    case_schema=case_schema,
                    case_control_schema=case_control_schema,
                    shorthand_block_schema=shorthand_block_schema,
                    source_root_require_prefix_schema=source_root_require_prefix_schema,
                    nominal_if_else_schema=nominal_if_else_schema,
                    other_selectors=_unrelated_schema_selectors(legacy_constructor_values),
                )
            else:
                block_ast_schema_enabled = False
            if ast_field_schema not in self._AST_FIELD_SCHEMAS:
                raise ProjectionError(f"unknown AST field schema: {ast_field_schema}")
        else:
            _validate_index_write_schema_tuple(
                profile="source-span",
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                property_schema=property_schema,
                nominal_constant_schema=nominal_constant_schema,
                union_type_schema=union_type_schema,
                method_ivar_assignment_schema=method_ivar_assignment_schema,
                method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
                index_read_schema=index_read_schema,
                visibility_receiver_method_schema=visibility_receiver_method_schema,
                visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
                block_parameter_schema=block_parameter_schema,
                case_schema=case_schema,
                case_control_schema=case_control_schema,
                shorthand_block_schema=shorthand_block_schema,
                index_write_schema=index_write_schema,
            )
            _validate_source_root_require_prefix_schema(
                profile="source-span",
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                property_schema=property_schema,
                nominal_constant_schema=nominal_constant_schema,
                union_type_schema=union_type_schema,
                method_ivar_assignment_schema=method_ivar_assignment_schema,
                method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
                index_read_schema=index_read_schema,
                visibility_receiver_method_schema=visibility_receiver_method_schema,
                visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
                block_parameter_schema=block_parameter_schema,
                index_write_schema=index_write_schema,
                case_schema=case_schema,
                case_control_schema=case_control_schema,
                shorthand_block_schema=shorthand_block_schema,
                source_root_require_prefix_schema=source_root_require_prefix_schema,
                nominal_if_else_schema=nominal_if_else_schema,
                unary_not_schema=unary_not_schema,
            )
            _validate_unary_not_schema(
                profile="source-span",
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                property_schema=property_schema,
                nominal_constant_schema=nominal_constant_schema,
                union_type_schema=union_type_schema,
                method_ivar_assignment_schema=method_ivar_assignment_schema,
                method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
                index_read_schema=index_read_schema,
                visibility_receiver_method_schema=visibility_receiver_method_schema,
                visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
                block_parameter_schema=block_parameter_schema,
                index_write_schema=index_write_schema,
                case_schema=case_schema,
                case_control_schema=case_control_schema,
                shorthand_block_schema=shorthand_block_schema,
                source_root_require_prefix_schema=source_root_require_prefix_schema,
                nominal_if_else_schema=nominal_if_else_schema,
                unary_not_schema=unary_not_schema,
            )
            block_ast_schema_enabled = _validate_block_ast_schema(
                profile="source-span",
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                block_parameter_schema=block_parameter_schema,
                block_ast_schema=block_ast_schema,
                unary_not_schema=unary_not_schema,
                property_schema=property_schema,
                nominal_constant_schema=nominal_constant_schema,
                union_type_schema=union_type_schema,
                method_ivar_assignment_schema=method_ivar_assignment_schema,
                method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
                index_read_schema=index_read_schema,
                visibility_receiver_method_schema=visibility_receiver_method_schema,
                visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
                index_write_schema=index_write_schema,
                case_schema=case_schema,
                case_control_schema=case_control_schema,
                shorthand_block_schema=shorthand_block_schema,
                source_root_require_prefix_schema=source_root_require_prefix_schema,
                nominal_if_else_schema=nominal_if_else_schema,
                other_selectors=_unrelated_schema_selectors(legacy_constructor_values),
            )
            ast_field_schema, block_parameter_schema = _normalize_block_parameter_schema(
                ast_field_schema, block_parameter_schema,
            )
            if ast_field_schema not in self._AST_FIELD_SCHEMAS:
                raise ProjectionError(f"unknown AST field schema: {ast_field_schema}")
            if union_type_schema not in {None, "union-type-v1"}:
                raise ProjectionError(f"unknown union type projection schema: {union_type_schema}")
            if method_ivar_assignment_schema not in {None, "method-ivar-assignment-v1"}:
                raise ProjectionError(
                    f"unknown method instance-variable assignment projection schema: {method_ivar_assignment_schema}"
                )
            if method_ivar_generic_parameter_schema not in {None, "method-ivar-generic-parameter-v1"}:
                raise ProjectionError(
                    "unknown method instance-variable Generic parameter projection schema: "
                    f"{method_ivar_generic_parameter_schema}"
                )
            if index_read_schema not in {None, "index-read-v1"}:
                raise ProjectionError(f"unknown index-read projection schema: {index_read_schema}")
            if visibility_receiver_method_schema not in {None, "visibility-receiver-method-v1"}:
                raise ProjectionError(
                    "unknown visibility receiver method projection schema: "
                    f"{visibility_receiver_method_schema}"
                )
            if visibility_receiver_class_variable_schema not in {None, "visibility-receiver-class-variable-v1"}:
                raise ProjectionError(
                    "unknown visibility receiver ClassVariable projection schema: "
                    f"{visibility_receiver_class_variable_schema}"
                )
            if shorthand_block_schema not in {None, "receiver-shorthand-block-projection-v1"}:
                raise ProjectionError(f"unknown shorthand-block projection schema: {shorthand_block_schema}")
            _validate_index_write_schema_tuple(
                profile="source-span",
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                property_schema=property_schema,
                nominal_constant_schema=nominal_constant_schema,
                union_type_schema=union_type_schema,
                method_ivar_assignment_schema=method_ivar_assignment_schema,
                method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
                index_read_schema=index_read_schema,
                visibility_receiver_method_schema=visibility_receiver_method_schema,
                visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
                block_parameter_schema=block_parameter_schema,
                case_schema=case_schema,
                case_control_schema=case_control_schema,
                shorthand_block_schema=shorthand_block_schema,
                index_write_schema=index_write_schema,
            )
            exact_visibility_composition = _is_exact_source_span_block_visibility_method_composition(
                profile=profile,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                block_parameter_schema=block_parameter_schema,
                block_ast_schema=block_ast_schema,
                visibility_receiver_method_schema=visibility_receiver_method_schema,
                unary_not_schema=unary_not_schema,
                other_selectors=_unrelated_schema_selectors(legacy_constructor_values),
            )
            if block_parameter_schema is not None and index_write_schema is None and (
                def_field_schema != "call-block-full-ast-v1"
                or ast_field_schema != "generic-types-v2"
                or any(selector is not None for selector in (
                    case_schema, case_control_schema, property_schema, nominal_constant_schema,
                    union_type_schema, method_ivar_assignment_schema,
                    method_ivar_generic_parameter_schema, index_read_schema,
                    visibility_receiver_class_variable_schema,
                    shorthand_block_schema,
                ))
                or (
                    visibility_receiver_method_schema is not None
                    and not exact_visibility_composition
                )
            ):
                raise ProjectionError(
                    "call-block-params-v1 requires call-block-full-ast-v1 Def and generic-types-v2 AST "
                    "schemas without other owner selectors"
                )
            if shorthand_block_schema is not None and (
                property_schema is not None or nominal_constant_schema is not None or union_type_schema is not None or
                method_ivar_assignment_schema is not None or method_ivar_generic_parameter_schema is not None or
                index_read_schema is not None or visibility_receiver_method_schema is not None or
                visibility_receiver_class_variable_schema is not None or case_schema is not None or
                case_control_schema is not None or def_field_schema != "call-block-full-ast-v1" or
                ast_field_schema != "generic-types-v2"
            ):
                raise ProjectionError(
                    "receiver-shorthand-block-projection-v1 requires call-block-full-ast-v1 Def and "
                    "generic-types-v2 AST schemas without other owner selectors"
                )
            if visibility_receiver_class_variable_schema is not None and (
                visibility_receiver_method_schema is not None or property_schema is not None or
                nominal_constant_schema is not None or union_type_schema is not None or
                method_ivar_assignment_schema is not None or method_ivar_generic_parameter_schema is not None or
                index_read_schema is not None or case_schema is not None or case_control_schema is not None or
                def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2"
            ):
                raise ProjectionError(
                    "visibility-receiver-class-variable-v1 requires call-block-full-ast-v1 Def and "
                    "generic-types-v2 AST schemas without other owner selectors"
                )
            if visibility_receiver_method_schema is not None and (
                property_schema is not None or nominal_constant_schema is not None or union_type_schema is not None or
                method_ivar_assignment_schema is not None or method_ivar_generic_parameter_schema is not None or
                index_read_schema is not None or
                (case_schema is not None and not case_visibility_enabled) or case_control_schema is not None or
                def_field_schema != "call-block-full-ast-v1" or
                (ast_field_schema != "generic-types-v2" and not case_visibility_enabled)
            ):
                raise ProjectionError(
                    "visibility-receiver-method-v1 requires call-block-full-ast-v1 Def and "
                    "generic-types-v2 AST schemas without other owner selectors or the exact Case composition"
                )
            if index_read_schema is not None and (
                property_schema is not None or nominal_constant_schema is not None or union_type_schema is not None or
                method_ivar_assignment_schema is not None or method_ivar_generic_parameter_schema is not None or
                case_schema is not None or case_control_schema is not None or
                def_field_schema != "shared-types-v1" or ast_field_schema != "generic-types-v2"
            ):
                raise ProjectionError(
                    "index-read-v1 requires shared-types-v1 Def and generic-types-v2 AST "
                    "schemas without other owner selectors"
                )
            if method_ivar_assignment_schema is not None and (
                property_schema is not None or nominal_constant_schema is not None or union_type_schema is not None or
                case_schema is not None or case_control_schema is not None or
                def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2"
            ):
                raise ProjectionError(
                    "method-ivar-assignment-v1 requires call-block-full-ast-v1 Def and generic-types-v2 AST "
                    "schemas without other owner selectors"
                )
            if method_ivar_generic_parameter_schema is not None and (
                property_schema is not None or nominal_constant_schema is not None or union_type_schema is not None or
                method_ivar_assignment_schema is not None or case_schema is not None or case_control_schema is not None or
                def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2"
            ):
                raise ProjectionError(
                    "method-ivar-generic-parameter-v1 requires call-block-full-ast-v1 Def and "
                    "generic-types-v2 AST schemas without other owner selectors"
                )
            if ast_field_schema == "generic-types-v1" and def_field_schema != "shared-types-v1":
                raise ProjectionError("generic-types-v1 requires the shared-types-v1 Def field schema")
            if ast_field_schema == "generic-types-v2" and def_field_schema != "call-block-full-ast-v1" and not (
                def_field_schema == "shared-types-v1" and
                (union_type_schema == "union-type-v1" or index_read_schema == "index-read-v1")
            ):
                raise ProjectionError("generic-types-v2 requires the call-block-full-ast-v1 Def field schema")
            if case_schema not in {None, "case-when-full-ast-v1"}:
                raise ProjectionError(f"unknown Case projection schema: {case_schema}")
            if case_schema is not None and (
                def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "call-block-full-ast-v1"
            ):
                raise ProjectionError("case-when-full-ast-v1 requires call-block-full-ast-v1 Def and AST schemas")
            if case_control_schema not in {None, "case-when-control-full-ast-v1"}:
                raise ProjectionError(f"unknown Case-control projection schema: {case_control_schema}")
            if case_control_schema is not None and (
                case_schema != "case-when-full-ast-v1"
                or def_field_schema != "call-block-full-ast-v1"
                or ast_field_schema != "call-block-full-ast-v1"
            ):
                raise ProjectionError(
                    "case-when-control-full-ast-v1 requires case-when-full-ast-v1 and call-block-full-ast-v1 Def/AST schemas"
                )
            if property_schema not in {None, "property-nominal-v1"}:
                raise ProjectionError(f"unknown Property projection schema: {property_schema}")
            if property_schema is not None and (
                def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2"
            ):
                raise ProjectionError(
                    "property-nominal-v1 requires generic-types-v2 AST and call-block-full-ast-v1 Def schemas"
                )
            if nominal_constant_schema not in {None, "nominal-constant-v1"}:
                raise ProjectionError(f"unknown nominal constant projection schema: {nominal_constant_schema}")
            if nominal_constant_schema is not None and (
                property_schema != "property-nominal-v1" or
                def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2"
            ):
                raise ProjectionError(
                    "nominal-constant-v1 requires property-nominal-v1 with generic-types-v2 AST "
                    "and call-block-full-ast-v1 Def schemas"
                )
            if union_type_schema not in {None, "union-type-v1"}:
                raise ProjectionError(f"unknown union type projection schema: {union_type_schema}")
            if union_type_schema is not None and (
                property_schema is not None or nominal_constant_schema is not None or case_schema is not None or
                def_field_schema != "shared-types-v1" or ast_field_schema != "generic-types-v2"
            ):
                raise ProjectionError(
                    "union-type-v1 requires shared-types-v1 Def and generic-types-v2 AST schemas "
                    "without other owner selectors"
                )
        self.source = source
        self.def_field_schema = def_field_schema
        self.ast_field_schema = ast_field_schema
        self.tuple_literal_schema = requested_tuple_selector if tuple_literal_enabled else None
        self._tuple_source_index: Any | None = None
        self.generic_value_schema = (
            requested_generic_value_selector if generic_value_enabled else None
        )
        self._generic_value_projection_plan: Any | None = None
        # Retain the exact selector identity for helper dispatch and audits;
        # truthiness remains the existing feature gate below.
        self.block_parameter_schema = block_parameter_schema
        self.block_ast_schema = _BLOCK_AST_SCHEMA if block_ast_schema_enabled else None
        self.case_schema = case_schema
        self.case_control_schema = case_control_schema
        self.property_schema = property_schema
        self.nominal_constant_schema = nominal_constant_schema
        self.union_type_schema = union_type_schema
        self.method_ivar_assignment_schema = method_ivar_assignment_schema
        self.method_ivar_generic_parameter_schema = method_ivar_generic_parameter_schema
        self.index_read_schema = index_read_schema
        self.index_write_schema = index_write_schema
        self.source_root_require_prefix_schema = source_root_require_prefix_schema
        self.nominal_if_else_schema = nominal_if_else_schema
        self.elsif_chain_schema = elsif_chain_schema if self_elsif_chain_enabled else None
        self.assignment_rhs_if_schema = assignment_rhs_if_schema if assignment_enabled else None
        self._assignment_rhs_if_projection_plan: Any | None = None
        self.nominal_unless_else_schema = nominal_unless_else_schema
        self.unary_not_schema = unary_not_schema
        self.is_a_predicate_schema = is_a_predicate_schema
        self.ternary_expression_schema = ternary_expression_schema
        self._is_a_predicate_route = is_a_predicate_route
        self._is_a_predicate_source_index: Any | None = None
        self._direct_self_is_a_owner_plan: Any | None = None
        self.visibility_multiline_signature_schema = visibility_multiline_signature_schema
        self.empty_typed_hash_schema = empty_typed_hash_schema
        self._empty_typed_hash_route = empty_hash_route
        self._empty_typed_hash_projection_plan: Any | None = None
        self.empty_typed_array_schema = empty_typed_array_schema
        self._empty_typed_array_route = empty_array_route
        self._empty_typed_array_projection_plan: Any | None = None
        self.raw_char_literal_schema = raw_char_literal_schema
        self.method_keyword_separator_schema = method_keyword_separator_schema
        self.loop_transfer_schema = loop_transfer_schema
        self.floor_division_schema = floor_division_schema
        self.function_control_flow_schema = (
            requested_function_control_flow_schema if function_control_flow_enabled else None
        )
        self._function_control_flow_projection_plan: Any | None = None
        self.implicit_method_call_block_schema = (
            requested_implicit_method_call_block_schema if implicit_method_call_block_enabled else None
        )
        self._implicit_method_call_block_projection_plan: Any | None = None
        self.return_while_mode = return_while_mode if return_while_enabled else None
        self._return_while_projection_plan: Any | None = None
        self.named_call_arguments_schema = (
            named_call_arguments_schema if named_call_arguments_enabled else None
        )
        self._named_call_arguments_projection_plan: Any | None = None
        self._break_next_projection_plan: Any | None = None
        self._elsif_chain_projection_plan: dict[int, Any] | None = None
        self._receiver_brace_control_projection_plan: Any | None = None
        self.profile = profile
        self._visibility_multiline_signature_plan: Any | None = None
        self.visibility_receiver_method_schema = visibility_receiver_method_schema
        self.visibility_receiver_class_variable_schema = visibility_receiver_class_variable_schema
        self.shorthand_block_schema = shorthand_block_schema
        self._shorthand_projection_plan: Any | None = None
        self._index_write_projection_plan: Any | None = None
        self._unary_not_source_index: Any | None = None
        self._not_call_block_ownership_plan: Any | None = None
        self._active_projection_root: dict[str, Any] | None = None
        self._active_visibility_receiver_class_variable_owner: object | None = None
        self._case_control_body_refs: set[int] = set()
        self._method_keyword_separator_markers_projected = 0
        self.positions = PositionMap(source)
        self.next_id = 0
        self.derived: list[dict[str, Any]] = []
        self.seen_refs: set[int] = set()
        self._pin_location_replay_events: list[Any] = []

    @property
    def uses_full_ast_fields(self) -> bool:
        return self.ast_field_schema in self._FULL_AST_SCHEMAS

    @classmethod
    def validate_pin_def_field_schema(cls, ast: Any, schema: str) -> None:
        """Require the selected, explicit Def field contract throughout a pin AST."""
        if schema not in cls._DEF_FIELD_SCHEMAS:
            raise ProjectionError(f"unknown Def field schema: {schema}")
        expected = cls._DEF_FIELD_SCHEMAS[schema]
        pending = [ast]
        while pending:
            value = pending.pop()
            if isinstance(value, dict):
                if value.get("kind") == "Crystal::Def":
                    fields = value.get("fields")
                    if not isinstance(fields, dict):
                        raise ProjectionError("Crystal::Def has no field object")
                    observed = set(fields)
                    if observed != expected:
                        missing = sorted(expected - observed)
                        extra = sorted(observed - expected)
                        raise ProjectionError(
                            f"Crystal::Def fields do not match {schema}: missing={missing} extra={extra}"
                        )
                    if schema == "legacy-v1" and fields["free_vars"] is not None:
                        raise ProjectionError("legacy-v1 Crystal::Def free_vars must be null")
                    if schema == "call-block-full-ast-v1" and (
                        fields["has_doc"] is not False or fields["has_free_vars"] is not False
                    ):
                        raise ProjectionError("call-block-full-ast-v1 Crystal::Def doc/free-vars flags must be false")
                pending.extend(value.values())
            elif isinstance(value, list):
                pending.extend(value)

    @classmethod
    def validate_pin_char_literal_schema(cls, ast: Any, raw_char_literal_schema: str | None) -> None:
        """Reject CharLiteral unless its one explicit, closed leaf schema is selected."""
        if raw_char_literal_schema not in {None, _RAW_CHAR_LITERAL_SCHEMA}:
            raise ProjectionError(f"unknown raw CharLiteral projection schema: {raw_char_literal_schema}")
        if raw_char_literal_schema == _RAW_CHAR_LITERAL_SCHEMA and not isinstance(ast, dict):
            raise ProjectionError("raw-char-literal-v1 requires a complete Pin AST object")
        pending = [ast]
        while pending:
            value = pending.pop()
            if isinstance(value, dict):
                if value.get("kind") == "Crystal::CharLiteral":
                    if raw_char_literal_schema != _RAW_CHAR_LITERAL_SCHEMA:
                        raise ProjectionError("Crystal::CharLiteral requires the raw-char-literal-v1 selector")
                    fields = value.get("fields")
                    payload = fields.get("value") if isinstance(fields, dict) else None
                    children = value.get("children")
                    if (
                        not isinstance(fields, dict)
                        or set(fields) != {"value"}
                        or not isinstance(payload, dict)
                        or set(payload) != {"$char"}
                        or type(payload.get("$char")) is not int
                        or not 0 <= payload["$char"] <= 0x10FFFF
                        or 0xD800 <= payload["$char"] <= 0xDFFF
                        or not isinstance(children, list)
                        or children
                        or value.get("name_location") is not None
                    ):
                        raise ProjectionError(
                            "raw-char-literal-v1 Crystal::CharLiteral requires one scalar value, no children, "
                            "and no name location"
                        )
                pending.extend(value.values())
            elif isinstance(value, list):
                pending.extend(value)

    @classmethod
    def validate_pin_ast_field_schema(
        cls,
        ast: Any,
        schema: str,
        *,
        block_parameter_schema: str | None = None,
        block_ast_schema: str | None = None,
        case_control_schema: str | None = None,
        nominal_if_else_schema: str | None = None,
        elsif_chain_schema: str | None = None,
        assignment_rhs_if_schema: str | None = None,
        nominal_unless_else_schema: str | None = None,
        unary_not_schema: str | None = None,
        loop_transfer_schema: str | None = None,
        is_a_predicate_schema: str | None = None,
        ternary_expression_schema: str | None = None,
        raw_char_literal_schema: str | None = None,
        method_keyword_separator_schema: str | None = None,
        tuple_literal_schema: str | None = None,
        function_control_flow_schema: str | None = None,
        source_length: int | None = None,
        source_bytes: bytes | None = None,
        return_while_mode: str | None = None,
        return_while_plan: Any | None = None,
        candidate_root: dict[str, Any] | None = None,
        defer_return_while: bool = False,
    ) -> None:
        """Validate the selected explicit field contracts in a pin AST."""
        if schema not in cls._AST_FIELD_SCHEMAS:
            raise ProjectionError(f"unknown AST field schema: {schema}")
        if tuple_literal_schema not in {None, _TUPLE_LITERAL_SCHEMA}:
            raise ProjectionError(f"unknown TupleLiteral projection selector: {tuple_literal_schema}")
        if tuple_literal_schema is not None and schema != "generic-types-v2":
            raise ProjectionError("tuple-full-ast-v1 requires the generic-types-v2 AST field schema")
        tuple_source_index = None
        if tuple_literal_schema is not None:
            if source_bytes is None:
                raise ProjectionError("tuple-full-ast-v1 Pin validation requires exact source bytes")
            tuple_module = _tuple_literal_projection_module()
            try:
                tuple_source_index = tuple_module.TupleLiteralSourceIndex(source_bytes)
            except tuple_module.TupleLiteralProjectionError as error:
                raise ProjectionError(str(error)) from error
        if return_while_mode is not None:
            return_while_module = _return_while_projection_module()
            if (
                return_while_mode not in {
                    return_while_module.SELECTOR,
                    return_while_module.RETURN_WHILE_INDEX_READ_SELECTOR,
                }
                or schema != "generic-types-v2"
            ):
                raise ProjectionError(
                    f"{return_while_mode} requires the generic-types-v2 AST field schema"
                )
            if return_while_plan is None:
                if not defer_return_while or candidate_root is not None:
                    raise ProjectionError(
                        f"{return_while_mode} Pin validation requires its exact complete-root plan"
                    )
            else:
                if (
                    defer_return_while
                    or candidate_root is None
                    or source_bytes is None
                    or getattr(return_while_plan, "mode", None) != return_while_mode
                    or not return_while_plan.matches(source_bytes, candidate_root)
                ):
                    raise ProjectionError(
                        f"{return_while_mode} Pin validation is not bound to the projected complete root"
                    )
        elif return_while_plan is not None or candidate_root is not None or defer_return_while:
            raise ProjectionError("Return/While plan arguments require an exact selected Return/While mode")
        return_while_positions = PositionMap(source_bytes) if (
            return_while_mode is not None and return_while_plan is not None and source_bytes is not None
        ) else None
        if raw_char_literal_schema not in {None, _RAW_CHAR_LITERAL_SCHEMA}:
            raise ProjectionError(f"unknown raw CharLiteral projection schema: {raw_char_literal_schema}")
        if raw_char_literal_schema is not None and schema != "generic-types-v2":
            raise ProjectionError("raw-char-literal-v1 requires the generic-types-v2 AST field schema")
        cls.validate_pin_char_literal_schema(ast, raw_char_literal_schema)
        marker_module = _method_keyword_separator_module()
        try:
            marker_module.validate_pin_ast(ast, source_bytes, method_keyword_separator_schema)
        except marker_module.MethodKeywordSeparatorProjectionError as error:
            raise ProjectionError(str(error)) from error
        if block_ast_schema not in {None, _BLOCK_AST_SCHEMA}:
            raise ProjectionError(f"unknown Block AST field schema: {block_ast_schema}")
        if block_ast_schema is not None and (
            schema != "generic-types-v2" or block_parameter_schema != _BLOCK_PARAMETER_SCHEMA
        ):
            raise ProjectionError(
                "source-span-full-ast-block-v1 requires generic-types-v2 and call-block-params-v1"
            )
        if case_control_schema not in {None, "case-when-control-full-ast-v1"}:
            raise ProjectionError(f"unknown Case-control projection schema: {case_control_schema}")
        if nominal_if_else_schema not in {None, _NOMINAL_IF_ELSE_SCHEMA}:
            raise ProjectionError(f"unknown nominal If/else projection schema: {nominal_if_else_schema}")
        if nominal_if_else_schema is not None and schema != "generic-types-v2":
            raise ProjectionError("nominal-if-else-v1 requires the generic-types-v2 AST field schema")
        if elsif_chain_schema not in {None, "if-elsif-chain-v1"}:
            raise ProjectionError(f"unknown If-chain projection schema: {elsif_chain_schema}")
        if elsif_chain_schema is not None and schema != "generic-types-v2":
            raise ProjectionError("if-elsif-chain-v1 requires the generic-types-v2 AST field schema")
        if assignment_rhs_if_schema not in {None, "assignment-rhs-if-v1"}:
            raise ProjectionError(f"unknown assignment-RHS If projection schema: {assignment_rhs_if_schema}")
        if assignment_rhs_if_schema is not None and schema != "generic-types-v2":
            raise ProjectionError("assignment-rhs-if-v1 requires the generic-types-v2 AST field schema")
        if nominal_unless_else_schema not in {None, "nominal-unless-else-v1"}:
            raise ProjectionError(f"unknown nominal Unless/else projection schema: {nominal_unless_else_schema}")
        if nominal_unless_else_schema is not None and schema != "generic-types-v2":
            raise ProjectionError("nominal-unless-else-v1 requires the generic-types-v2 AST field schema")
        if unary_not_schema not in {None, _UNARY_NOT_SCHEMA}:
            raise ProjectionError(f"unknown unary Not projection schema: {unary_not_schema}")
        if unary_not_schema is not None and schema != "generic-types-v2":
            raise ProjectionError("unary-not-v1 requires the generic-types-v2 AST field schema")
        if loop_transfer_schema not in {None, _LOOP_TRANSFER_SCHEMA}:
            raise ProjectionError(f"unknown loop-transfer projection schema: {loop_transfer_schema}")
        if loop_transfer_schema is not None and schema != "generic-types-v2":
            raise ProjectionError("loop-transfer-full-ast-v1 requires the generic-types-v2 AST field schema")
        if is_a_predicate_schema not in {None, _IS_A_PREDICATE_SCHEMA}:
            raise ProjectionError(f"unknown IsA predicate schema: {is_a_predicate_schema}")
        if is_a_predicate_schema is not None and schema != _IS_A_PREDICATE_AST_SCHEMA:
            raise ProjectionError("is-a-predicate-v1 requires the generic-types-v2 AST field schema")
        if ternary_expression_schema not in {None, _TERNARY_EXPRESSION_SCHEMA}:
            raise ProjectionError(f"unknown ternary expression schema: {ternary_expression_schema}")
        if ternary_expression_schema is not None and schema != _IS_A_PREDICATE_AST_SCHEMA:
            raise ProjectionError("ternary-expression-v1 requires the generic-types-v2 AST field schema")
        if function_control_flow_schema not in {None, "source-span-function-if-while-v1"}:
            raise ProjectionError(
                f"unknown FunctionDef control-flow projection schema: {function_control_flow_schema}"
            )
        if function_control_flow_schema is not None and schema != "generic-types-v2":
            raise ProjectionError(
                "source-span-function-if-while-v1 requires the generic-types-v2 AST field schema"
            )
        assignment_position_map = (
            PositionMap(source_bytes)
            if assignment_rhs_if_schema == "assignment-rhs-if-v1" and source_bytes is not None
            else None
        )
        function_control_position_map = (
            PositionMap(source_bytes)
            if function_control_flow_schema == "source-span-function-if-while-v1"
            and source_bytes is not None
            else None
        )
        pending = [ast]
        while pending:
            value = pending.pop()
            if isinstance(value, dict):
                kind = value.get("kind")
                if kind == "Crystal::TupleLiteral":
                    if tuple_literal_schema != _TUPLE_LITERAL_SCHEMA or tuple_source_index is None:
                        raise ProjectionError(
                            "Crystal::TupleLiteral requires the explicit tuple-full-ast-v1 selector"
                        )
                    try:
                        _tuple_literal_projection_module().validate_pin_tuple_literal(
                            value, tuple_source_index,
                        )
                    except _tuple_literal_projection_module().TupleLiteralProjectionError as error:
                        raise ProjectionError(str(error)) from error
                if kind in {"Crystal::Break", "Crystal::Next"}:
                    if loop_transfer_schema != _LOOP_TRANSFER_SCHEMA:
                        raise ProjectionError(
                            f"{kind} requires the loop-transfer-full-ast-v1 selector"
                        )
                    children = value.get("children")
                    if value.get("fields") != {} or value.get("name_location") is not None:
                        raise ProjectionError(
                            f"loop-transfer-full-ast-v1 {kind} requires empty fields and no name location"
                        )
                    if not isinstance(children, list) or len(children) not in {0, 1}:
                        raise ProjectionError(
                            f"loop-transfer-full-ast-v1 {kind} requires zero or one exp child"
                        )
                    if children and (
                        not isinstance(children[0], dict)
                        or set(children[0]) != {"edge", "node"}
                        or children[0].get("edge") != "exp"
                        or not isinstance(children[0].get("node"), dict)
                    ):
                        raise ProjectionError(
                            f"loop-transfer-full-ast-v1 {kind} value child must use the exp edge"
                        )
                if kind == "Crystal::IsA":
                    fields = value.get("fields")
                    if is_a_predicate_schema is None and isinstance(fields, dict) and fields.get("nil_check") is True:
                        # Crystal::IsA(nil_check=true) is the existing Pin form
                        # of the separately measured `.nil?` projection. Keep
                        # that legacy route independent of the new ordinary
                        # IsAPredicate selector.
                        pass
                    elif is_a_predicate_schema != _IS_A_PREDICATE_SCHEMA:
                        raise ProjectionError("Crystal::IsA requires the is-a-predicate-v1 selector")
                    else:
                        module = _is_a_predicate_module()
                        try:
                            module.validate_pin_is_a_node(value)
                        except module.IsAPredicateProjectionError as error:
                            raise ProjectionError(str(error)) from error
                if kind == "Crystal::Block" and block_ast_schema == _BLOCK_AST_SCHEMA:
                    fields = value.get("fields")
                    expected = {
                        "argument_count", "splat_index", "has_splat", "has_unpacks", "unpack_indices",
                    }
                    if not isinstance(fields, dict) or set(fields) != expected:
                        raise ProjectionError(
                            "source-span-full-ast-block-v1 Crystal::Block fields do not match the full AST schema"
                        )
                    if (
                        type(fields.get("argument_count")) is not int
                        or fields["argument_count"] < 0
                        or fields.get("splat_index") is not None
                        or fields.get("has_splat") is not False
                        or fields.get("has_unpacks") is not False
                        or fields.get("unpack_indices") != []
                    ):
                        raise ProjectionError(
                            "source-span-full-ast-block-v1 requires simple parameters without splat or unpacks"
                        )
                if kind == "Crystal::Not":
                    if unary_not_schema != _UNARY_NOT_SCHEMA:
                        raise ProjectionError("Crystal::Not requires the unary-not-v1 AST selector")
                    if value.get("fields") != {}:
                        raise ProjectionError("unary-not-v1 Crystal::Not must have an empty field object")
                    children = value.get("children")
                    if not isinstance(children, list) or len(children) != 1 or not isinstance(children[0], dict):
                        raise ProjectionError("unary-not-v1 Crystal::Not must have exactly one child")
                    child = children[0]
                    if (
                        set(child) != {"edge", "node"}
                        or child.get("edge") != "exp"
                        or not isinstance(child.get("node"), dict)
                        or not isinstance(child["node"].get("kind"), str)
                        or not child["node"]["kind"]
                    ):
                        raise ProjectionError("unary-not-v1 Crystal::Not child edge must be exp")
                if kind in {"Crystal::If", "Crystal::Unless"}:
                    fields = value.get("fields")
                    if not isinstance(fields, dict):
                        raise ProjectionError(f"{kind} has no field object")
                    if return_while_mode is not None:
                        if defer_return_while:
                            # The preflight deliberately defers only If/Unless
                            # field variants. A complete-root source plan and
                            # this exact Pin are checked again after projection.
                            pending.extend(value.values())
                            continue
                        try:
                            return_while_handled = _validate_return_while_pin_control(
                                value,
                                kind.removeprefix("Crystal::"),
                                source_bytes,
                                return_while_positions,
                                return_while_plan,
                            )
                        except return_while_module.ReturnWhileProjectionError as error:
                            raise ProjectionError(str(error)) from error
                        if return_while_handled:
                            pending.extend(value.values())
                            continue
                    children = value.get("children")
                    direct_is_a_condition = (
                        isinstance(children, list)
                        and len(children) == 3
                        and isinstance(children[0], dict)
                        and set(children[0]) == {"edge", "node"}
                        and children[0].get("edge") == "cond"
                        and isinstance(children[0].get("node"), dict)
                        and children[0]["node"].get("kind") == "Crystal::IsA"
                    )
                    if kind == "Crystal::If" and fields.get("ternary") is True:
                        if ternary_expression_schema != _TERNARY_EXPRESSION_SCHEMA:
                            raise ProjectionError("Crystal::If ternary=true requires ternary-expression-v1")
                        if type(source_length) is not int or source_length < 0:
                            raise ProjectionError("ternary-expression-v1 Pin validation requires exact source length")
                        module = _ternary_expression_module()
                        try:
                            module.validate_pin_ternary_node(value, source_length=source_length)
                        except module.TernaryProjectionError as error:
                            raise ProjectionError(str(error)) from error
                        pending.extend(value.values())
                        continue
                    if (
                        is_a_predicate_schema == _IS_A_PREDICATE_SCHEMA
                        and direct_is_a_condition
                        and fields.get("else_location") is not None
                    ):
                        module = _is_a_predicate_module()
                        try:
                            module.validate_pin_is_a_control(value)
                        except module.IsAPredicateProjectionError as error:
                            raise ProjectionError(str(error)) from error
                        # This exact profile owns measured explicit IsA If/Unless
                        # controls without opting into either legacy else selector.
                        pending.extend(value.values())
                        continue
                    if case_control_schema == "case-when-control-full-ast-v1":
                        expected = {"has_else", "else_location", "end_keyword_at_end_location"}
                        if kind == "Crystal::If":
                            expected.add("ternary")
                        if set(fields) != expected:
                            raise ProjectionError(f"{kind} fields do not match the Case-control full-AST schema")
                        if (
                            fields.get("has_else") is not False
                            or fields.get("else_location") is not None
                            or fields.get("end_keyword_at_end_location") is not True
                        ):
                            raise ProjectionError(f"{kind} Case-control audit fields do not match source-owned no-else form")
                        if kind == "Crystal::If" and fields.get("ternary") is not False:
                            raise ProjectionError("Crystal::If Case-control ternary field must be false")
                    elif assignment_rhs_if_schema == "assignment-rhs-if-v1" and kind == "Crystal::If":
                        expected = {"else_location", "ternary"}
                        if set(fields) != expected or fields.get("ternary") is not False:
                            raise ProjectionError(
                                "assignment-rhs-if-v1 Crystal::If fields require ternary=false and else_location"
                            )
                        else_location = fields.get("else_location")
                        if else_location is not None:
                            if not _nominal_if_else_module().validate_pin_else_location(else_location):
                                raise ProjectionError("assignment-rhs-if-v1 Crystal::If else_location is malformed")
                            if assignment_position_map is None or source_bytes is None:
                                raise ProjectionError(
                                    "assignment-rhs-if-v1 explicit else_location requires exact source bytes"
                                )
                            offset = else_location["byte_offset"]
                            if (
                                offset + 4 > len(source_bytes)
                                or source_bytes[offset:offset + 4] != b"else"
                                or assignment_position_map.at(offset) != else_location
                            ):
                                raise ProjectionError(
                                    "assignment-rhs-if-v1 Crystal::If else_location is not the exact authored else token"
                                )
                    elif (
                        function_control_flow_schema == "source-span-function-if-while-v1"
                        and kind == "Crystal::If"
                    ):
                        expected = {"else_location", "ternary"}
                        if set(fields) != expected or fields.get("ternary") is not False:
                            raise ProjectionError(
                                "source-span-function-if-while-v1 Crystal::If fields require ternary=false and else_location"
                            )
                        else_location = fields.get("else_location")
                        if else_location is not None:
                            if (
                                not _nominal_if_else_module().validate_pin_else_location(else_location)
                                or function_control_position_map is None
                                or source_bytes is None
                            ):
                                raise ProjectionError(
                                    "source-span-function-if-while-v1 else_location requires exact source bytes"
                                )
                            offset = else_location["byte_offset"]
                            if (
                                offset + 4 > len(source_bytes)
                                or source_bytes[offset : offset + 4] != b"else"
                                or function_control_position_map.at(offset) != else_location
                            ):
                                raise ProjectionError(
                                    "source-span-function-if-while-v1 Crystal::If else_location is not the exact authored else token"
                                )
                    elif nominal_if_else_schema == _NOMINAL_IF_ELSE_SCHEMA:
                        expected = {"else_location"}
                        if kind == "Crystal::If":
                            expected.add("ternary")
                        if set(fields) != expected:
                            raise ProjectionError(
                                f"{kind} fields do not match the nominal-if-else-v1 AST schema"
                            )
                        else_location = fields.get("else_location")
                        if kind == "Crystal::If":
                            if fields.get("ternary") is not False:
                                raise ProjectionError("nominal-if-else-v1 Crystal::If ternary field must be false")
                            if else_location is not None and not _nominal_if_else_module().validate_pin_else_location(
                                else_location
                            ):
                                raise ProjectionError("nominal-if-else-v1 Crystal::If else_location is malformed")
                        elif nominal_unless_else_schema == "nominal-unless-else-v1":
                            if not _nominal_unless_else_module().validate_pin_else_location(else_location):
                                raise ProjectionError("nominal-unless-else-v1 Crystal::Unless else_location is malformed")
                        elif else_location is not None:
                            raise ProjectionError("nominal-if-else-v1 Crystal::Unless must retain a null else_location")
                    elif elsif_chain_schema == "if-elsif-chain-v1":
                        expected = {"else_location"}
                        if kind == "Crystal::If":
                            expected.add("ternary")
                        if set(fields) != expected:
                            raise ProjectionError(
                                f"{kind} fields do not match the if-elsif-chain-v1 AST schema"
                            )
                        else_location = fields.get("else_location")
                        if kind == "Crystal::If":
                            if fields.get("ternary") is not False:
                                raise ProjectionError("if-elsif-chain-v1 Crystal::If ternary field must be false")
                            if else_location is not None and not _nominal_if_else_module().validate_pin_else_location(
                                else_location
                            ):
                                raise ProjectionError("if-elsif-chain-v1 Crystal::If else_location is malformed")
                        elif else_location is not None:
                            raise ProjectionError("if-elsif-chain-v1 Crystal::Unless must retain a null else_location")
                    elif schema == "legacy-v1":
                        expected = {"has_else_location"}
                        if kind == "Crystal::If":
                            expected.add("ternary")
                        if set(fields) != expected or fields.get("has_else_location") is not False:
                            raise ProjectionError(
                                f"{kind} fields do not match the legacy-v1 no-else contract"
                            )
                        if kind == "Crystal::If" and type(fields.get("ternary")) is not bool:
                            raise ProjectionError("legacy-v1 Crystal::If ternary field must be boolean")
                    else:
                        expected = {"else_location"}
                        if kind == "Crystal::If":
                            expected.add("ternary")
                        if set(fields) != expected or fields.get("else_location") is not None:
                            raise ProjectionError(
                                f"{kind} fields do not match the shared-types-v1 no-else contract"
                            )
                        if kind == "Crystal::If" and type(fields.get("ternary")) is not bool:
                            raise ProjectionError("shared-types-v1 Crystal::If ternary field must be boolean")
                pending.extend(value.values())
            elif isinstance(value, list):
                pending.extend(value)

    def _def_fields(self, fields: dict[str, Any]) -> dict[str, Any]:
        if set(fields) != self._DEF_BASE_FIELDS:
            raise ProjectionError("internal Crystal::Def fields do not match the projector contract")
        result = dict(fields)
        if self.def_field_schema == "legacy-v1":
            result["free_vars"] = None
        elif self.def_field_schema == "call-block-full-ast-v1":
            result["has_doc"] = False
            result["has_free_vars"] = False
        return result

    @staticmethod
    def _span(raw: dict[str, Any], field: str = "span") -> tuple[int, int]:
        span = raw.get(field)
        if not isinstance(span, list) or len(span) != 2 or any(type(part) is not int for part in span):
            raise ProjectionError(f"{raw.get('kind')} has no valid {field}")
        return span[0], span[1]

    def _call_block_declaration_end(self, raw: dict[str, Any], span: tuple[int, int]) -> None:
        """Validate the end token retained by the exact call-block wire profile."""
        end_span = self._span(raw, "end_span")
        if (end_span[0] < span[0] or end_span[1] != span[1] or
                end_span[1] - end_span[0] != 3 or self.source[end_span[0]:end_span[1]] != b"end"):
            raise ProjectionError("nominal declaration must own its exact closing end token")
        if end_span[0] > 0 and self.source[end_span[0] - 1] not in b" \t\r\n;":
            raise ProjectionError("nominal declaration end token has no left source boundary")
        following = self.source[end_span[1]:end_span[1] + 1]
        if following and (following[0] >= 0x80 or following[0] in b"_?!" or
                          0x30 <= following[0] <= 0x39 or 0x41 <= following[0] <= 0x5A or
                          0x61 <= following[0] <= 0x7A):
            raise ProjectionError("nominal declaration end token has no right source boundary")

    def _skip_syntax_trivia(self, start: int, end: int) -> int | None:
        if not 0 <= start <= end <= len(self.source):
            return None
        cursor = start
        while cursor < end:
            byte = self.source[cursor]
            if byte in (0x20, 0x09, 0x0A):
                cursor += 1
            elif byte == 0x0D:
                if cursor + 1 >= end or self.source[cursor + 1] != 0x0A:
                    return None
                cursor += 2
            elif byte == 0x23:
                cursor += 1
                while cursor < end and self.source[cursor] != 0x0A:
                    cursor += 1
                if cursor == end and end < len(self.source):
                    return None
            else:
                return cursor
        return cursor

    def _valid_generic_type_layout(
        self,
        base_span: tuple[int, int],
        argument_spans: list[tuple[int, int]],
        generic_span: tuple[int, int],
    ) -> bool:
        """Check one source-owned adjacent-base generic application and delimiters."""
        start, end = generic_span
        _base_start, base_end = base_span
        if (not argument_spans or start != base_span[0] or end - start < 3 or
                base_end >= end - 1 or self.source[base_end:base_end + 1] != b"(" or
                self.source[end - 1:end] != b")"):
            return False

        opener = base_end
        close = end - 1
        previous_end = opener + 1
        for index, (argument_start, argument_end) in enumerate(argument_spans):
            if (not previous_end <= argument_start < argument_end <= close or
                    (index > 0 and argument_start < argument_spans[index - 1][1])):
                return False
            token = self._skip_syntax_trivia(previous_end, argument_start)
            if index == 0:
                if token != argument_start:
                    return False
            else:
                if (token is None or token >= argument_start or self.source[token:token + 1] != b"," or
                        self._skip_syntax_trivia(token + 1, argument_start) != argument_start):
                    return False
            previous_end = argument_end

        tail = self._skip_syntax_trivia(previous_end, close)
        if tail == close:
            return True
        return (
            tail is not None and tail < close and self.source[tail:tail + 1] == b"," and
            self._skip_syntax_trivia(tail + 1, close) == close
        )

    def _valid_and_layout(self, left_span: tuple[int, int], right_span: tuple[int, int]) -> bool:
        left_end = left_span[1]
        right_start = right_span[0]
        if left_end > right_start:
            return False

        operator_start = left_end
        while operator_start < right_start and self.source[operator_start] in (0x20, 0x09):
            operator_start += 1
        operator_end = operator_start + 2
        if operator_end > right_start or self.source[operator_start:operator_end] != b"&&":
            return False

        cursor = operator_end
        while cursor < right_start:
            byte = self.source[cursor]
            if byte in (0x20, 0x09, 0x0A):
                cursor += 1
            elif byte == 0x0D:
                if cursor + 1 >= right_start or self.source[cursor + 1] != 0x0A:
                    return False
                cursor += 2
            elif byte == 0x23:
                newline = self.source.find(b"\n", cursor + 1, right_start)
                if newline < 0:
                    return False
                cursor = newline + 1
            else:
                return False
        return cursor == right_start

    def _skip_nil_predicate_trivia(self, start: int, end: int) -> int | None:
        """Skip the measured trivia accepted around a receiver nil? suffix."""
        if not 0 <= start <= end <= len(self.source):
            return None
        cursor = start
        while cursor < end:
            byte = self.source[cursor]
            if byte in (0x20, 0x09, 0x0A):
                cursor += 1
            elif byte == 0x0D:
                if cursor + 1 >= end or self.source[cursor + 1] != 0x0A:
                    return None
                cursor += 2
            elif byte == 0x23:
                newline = self.source.find(b"\n", cursor + 1, end)
                if newline < 0:
                    return None
                cursor = newline + 1
            else:
                return cursor
        return cursor

    def _valid_nil_predicate_layout(
        self, receiver_span: tuple[int, int], predicate_span: tuple[int, int]
    ) -> bool:
        receiver_start, receiver_end = receiver_span
        predicate_start, predicate_end = predicate_span
        if (receiver_start >= receiver_end or predicate_start != receiver_start or
                not receiver_end < predicate_end <= len(self.source)):
            return False

        dot = self._skip_nil_predicate_trivia(receiver_end, predicate_end)
        if dot is None or dot >= predicate_end or self.source[dot] != 0x2E:
            return False
        keyword = self._skip_nil_predicate_trivia(dot + 1, predicate_end)
        if keyword is None or self.source[keyword : keyword + 4] != b"nil?":
            return False
        suffix_end = keyword + 4

        if suffix_end < predicate_end and self.source[suffix_end] == 0x28:
            closing = self._skip_nil_predicate_trivia(suffix_end + 1, predicate_end)
            if closing is None or closing >= predicate_end or self.source[closing] != 0x29:
                return False
            suffix_end = closing + 1
        elif suffix_end < len(self.source) and self.source[suffix_end] in (0x20, 0x09):
            # The optional empty call is pinned only when its opening paren is
            # adjacent to '?'. Do not accept a clipped predicate before ` ()`.
            cursor = suffix_end
            while cursor < len(self.source) and self.source[cursor] in (0x20, 0x09):
                cursor += 1
            if cursor < len(self.source) and self.source[cursor] == 0x28:
                return False

        if suffix_end != predicate_end:
            return False

        # A keyword boundary is part of this exact production. In particular,
        # `nil?x` and a second `?` cannot be normalized as a complete predicate.
        if suffix_end < len(self.source):
            following = self.source[suffix_end]
            if (following == 0x28 or
                    following in b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_?!" or
                    following >= 0x80):
                # An adjacent opening paren belongs to this suffix only when
                # its complete empty pair was consumed above. Do not normalize
                # a clipped `nil?` span for a source that contains `nil?()`.
                return False
        return True

    def _valid_nilable_cast_layout(
        self,
        receiver_span: tuple[int, int],
        target_span: tuple[int, int],
        cast_span: tuple[int, int],
    ) -> bool:
        receiver_start, receiver_end = receiver_span
        target_start, target_end = target_span
        cast_start, cast_end = cast_span
        if (receiver_start >= receiver_end or cast_start != receiver_start or
                not 0 <= cast_start < cast_end <= len(self.source) or
                not receiver_end < target_start < target_end < cast_end):
            return False

        # Match the measured receiver-dot-keyword corridor. Complete comments,
        # CRLF, and newlines are accepted around the dot, but only horizontal
        # whitespace may separate `as?` from the opening parenthesis.
        dot = self._skip_nil_predicate_trivia(receiver_end, cast_end)
        if dot is None or dot >= cast_end or self.source[dot] != 0x2E:
            return False
        keyword = self._skip_nil_predicate_trivia(dot + 1, cast_end)
        if keyword is None or self.source[keyword : keyword + 3] != b"as?":
            return False
        opener = keyword + 3
        while opener < cast_end and self.source[opener] in (0x20, 0x09):
            opener += 1
        if opener >= cast_end or self.source[opener] != 0x28:
            return False

        if (self._skip_syntax_trivia(opener + 1, target_start) != target_start or
                self._skip_syntax_trivia(target_end, cast_end) is None):
            return False
        closing = self._skip_syntax_trivia(target_end, cast_end)
        if (closing is None or closing >= cast_end or self.source[closing] != 0x29 or
                closing + 1 != cast_end):
            return False
        return True

    def _operator_name_span(
        self,
        name: str,
        call_span: tuple[int, int],
        receiver_span: tuple[int, int],
        right_span: tuple[int, int],
    ) -> tuple[int, int]:
        """Recover the exact binary operator token between source-owned operands."""
        token = name.encode("ascii", errors="strict") if name in self._BINARY_OPERATOR_NAMES else b""
        if (not token or call_span != (receiver_span[0], right_span[1]) or
                receiver_span[1] > right_span[0]):
            raise ProjectionError("Operator Call has an unsupported name or operand corridor")
        candidates: list[tuple[int, int]] = []
        last_start = right_span[0] - len(token)
        for start in range(receiver_span[1], last_start + 1):
            end = start + len(token)
            if self.source[start:end] != token:
                continue
            if (self._skip_syntax_trivia(receiver_span[1], start) == start and
                    self._skip_syntax_trivia(end, right_span[0]) == right_span[0]):
                candidates.append((start, end))
        if len(candidates) != 1:
            raise ProjectionError("Operator Call must own one exact source token between its operands")
        return candidates[0]

    def _unary_operator_name_span(
        self,
        name: str,
        call_span: tuple[int, int],
        operand_span: tuple[int, int],
    ) -> tuple[int, int]:
        """Validate a source-owned unary +/- token directly before its operand."""
        token = name.encode("ascii", errors="strict") if name in {"+", "-"} else b""
        start, end = call_span
        operand_start, operand_end = operand_span
        token_end = start + len(token)
        if (
            not token
            or start >= token_end
            or token_end > operand_start
            or end != operand_end
            or self.source[start:token_end] != token
            or self._skip_syntax_trivia(token_end, operand_start) != operand_start
        ):
            raise ProjectionError("unary Operator Call must own one leading +/- token and its operand")
        return start, token_end

    def _skip_method_header_trivia(self, start: int, end: int) -> int | None:
        """Skip only the horizontal space/comments accepted in a method header."""
        if not 0 <= start <= end <= len(self.source):
            return None
        cursor = start
        while cursor < end:
            byte = self.source[cursor]
            if byte in (0x20, 0x09):
                cursor += 1
            elif byte == 0x23:
                cursor += 1
                while cursor < end and self.source[cursor] != 0x0A:
                    cursor += 1
                if cursor < end and self.source[cursor] == 0x0A:
                    return None
                if cursor == end and end < len(self.source):
                    return None
            else:
                return cursor
        return cursor

    def _method_header_gap_only(self, start: int, end: int, *, allow_lf: bool) -> bool:
        if not 0 <= start <= end <= len(self.source):
            return False
        return all(
            byte in (0x20, 0x09) or (allow_lf and byte == 0x0A)
            for byte in self.source[start:end]
        )

    def _skip_method_header_horizontal(self, start: int, end: int) -> int | None:
        if not 0 <= start <= end <= len(self.source):
            return None
        cursor = start
        while cursor < end and self.source[cursor] in (0x20, 0x09):
            cursor += 1
        return cursor

    def _skip_method_header_horizontal_lf(self, start: int, end: int) -> int | None:
        if not 0 <= start <= end <= len(self.source):
            return None
        cursor = start
        while cursor < end and self.source[cursor] in (0x20, 0x09, 0x0A):
            cursor += 1
        return cursor

    def _method_parameter_list_end(
        self,
        signature_start: int,
        signature_end: int,
        params: list[dict[str, Any]],
        *,
        allow_lf: bool,
    ) -> tuple[int, int]:
        if not 0 <= signature_start < signature_end <= len(self.source) or self.source[signature_start:signature_start + 1] != b"(":
            raise ProjectionError("parenthesized method signature must begin at its exact opening token")
        cursor = signature_start + 1
        if not params:
            close = self._skip_method_header_horizontal(cursor, signature_end)
            if close is None or close >= signature_end or self.source[close:close + 1] != b")":
                raise ProjectionError("empty method parameter lists admit only horizontal space before ')'")
            return close, close + 1
        for index, parameter in enumerate(params):
            parameter_start, parameter_end = self._span(parameter)
            if not self._method_header_gap_only(cursor, parameter_start, allow_lf=allow_lf):
                raise ProjectionError("method parameters must follow only horizontal space or the admitted LF gaps")
            cursor = parameter_end
            if index < len(params) - 1:
                comma = self._skip_method_header_horizontal(cursor, signature_end)
                if comma is None or comma >= signature_end or self.source[comma:comma + 1] != b",":
                    raise ProjectionError("method parameters must be separated by a same-line comma")
                cursor = comma + 1
            else:
                comma = self._skip_method_header_horizontal(cursor, signature_end)
                if comma is not None and comma < signature_end and self.source[comma:comma + 1] == b",":
                    close = (
                        self._skip_method_header_horizontal_lf(comma + 1, signature_end)
                        if allow_lf else self._skip_method_header_horizontal(comma + 1, signature_end)
                    )
                    if close is None or close >= signature_end or self.source[close:close + 1] != b")":
                        raise ProjectionError("a final method parameter comma must be followed by the owned closing parenthesis")
                    return close, close + 1
                close = (
                    self._skip_method_header_horizontal_lf(cursor, signature_end)
                    if allow_lf else self._skip_method_header_horizontal(cursor, signature_end)
                )
                if close is None or close >= signature_end or self.source[close:close + 1] != b")":
                    raise ProjectionError("the final method parameter must be followed by the owned closing parenthesis")
                return close, close + 1
        raise ProjectionError("method parameter list omitted its closing delimiter")

    @staticmethod
    def _children(raw: dict[str, Any]) -> list[dict[str, Any]]:
        children = raw.get("children")
        if not isinstance(children, list) or any(not isinstance(item, dict) for item in children):
            raise ProjectionError(f"{raw.get('kind')} children must be an ordered list")
        return children

    @staticmethod
    def _child_kind(raw: dict[str, Any]) -> str:
        kind = raw.get("kind")
        if not isinstance(kind, str):
            raise ProjectionError("candidate child is missing its syntax kind")
        return kind

    def _is_and_operand_kind(self, raw: dict[str, Any]) -> bool:
        kind = self._child_kind(raw)
        if kind == "Not":
            return self.unary_not_schema == _UNARY_NOT_SCHEMA
        return kind in self._AND_OPERAND_KINDS

    def _is_a_type_context(self, context: str) -> bool:
        """Admit type targets only under one of the exact validated IsA profiles."""
        return (
            context == "is-a-type"
            and (
                (
                    self._is_a_predicate_route == "is-a"
                    and self.profile == _IS_A_PREDICATE_PROFILE
                )
                or (
                    self._is_a_predicate_route == "ternary-expression"
                    and self.profile == _TERNARY_EXPRESSION_PROFILE
                )
            )
        )

    def _contains_child_kind(self, raw: dict[str, Any], kind: str) -> bool:
        if self._child_kind(raw) == kind:
            return True
        return any(self._contains_child_kind(child, kind) for child in self._children(raw))

    def _claim_ref(self, raw: dict[str, Any]) -> None:
        ref = raw.get("ref")
        if type(ref) is not int or ref < 0:
            raise ProjectionError(f"{raw.get('kind')} is missing a non-negative arena ref")
        if ref in self.seen_refs:
            raise ProjectionError(f"candidate node ref {ref} is repeated in the tree")
        start, end = self._span(raw)
        if not 0 <= start <= end <= len(self.source):
            raise ProjectionError(f"{raw.get('kind')} span [{start}, {end}) is outside the source revision")
        # Candidate spans are half-open byte ranges; validate both endpoints
        # against UTF-8 scalar boundaries even for collapsed adapter nodes.
        self.positions.at(start)
        if start < end:
            self.positions.end_at(start, end)
        self.seen_refs.add(ref)

    def _locs(
        self,
        span: tuple[int, int] | None,
        *,
        point: bool = False,
        name_span: tuple[int, int] | None = None,
    ) -> tuple[dict[str, Any] | None, dict[str, Any] | None, dict[str, Any] | None]:
        if span is None:
            return None, None, None
        start, end = span
        if not (0 <= start <= end <= len(self.source)):
            raise ProjectionError(f"source span [{start}, {end}) is outside its revision")
        location = self.positions.at(start)
        end_location = None if point or start == end else self.positions.end_at(start, end)
        name_location = self.positions.at(name_span[0]) if name_span else None
        if name_span:
            name_start, name_end = name_span
            if not (start <= name_start <= name_end <= end):
                raise ProjectionError("name span is outside its owning node")
        return location, end_location, name_location

    def _make(
        self,
        kind: str,
        span: tuple[int, int] | None,
        fields: dict[str, Any] | None = None,
        *,
        name_span: tuple[int, int] | None = None,
        point: bool = False,
        children: list[tuple[str, Callable[[], Projected]]] | None = None,
    ) -> Projected:
        node_id = self.next_id
        self.next_id += 1
        emitted_children = []
        for edge, emit in children or []:
            emitted_children.append({"edge": edge, "node": emit().node})
        location, end_location, name_location = self._locs(span, point=point, name_span=name_span)
        node = {
            "id": node_id,
            "kind": kind,
            "location": location,
            "end_location": end_location,
            "name_location": name_location,
            "fields": fields or {},
            "children": emitted_children,
        }
        return Projected(node, None if span is None else span[0], None if span is None else span[1])

    def _synthetic_nil(self, wrapped: Projected) -> Projected:
        if (wrapped.start_byte is None or wrapped.end_byte is None or wrapped.start_byte >= wrapped.end_byte or
                wrapped.node.get("location") is None or wrapped.node.get("end_location") is None):
            raise ProjectionError("synthetic Nil requires a nonempty located type operand")
        node_id = self.next_id
        self.next_id += 1
        node = {
            "id": node_id,
            "kind": "Crystal::Path",
            "location": dict(wrapped.node["location"]),
            "end_location": dict(wrapped.node["end_location"]),
            "name_location": dict(wrapped.node["name_location"]) if wrapped.node["name_location"] is not None else None,
            "fields": {"names": ["Nil"], "global": True, "visibility": "Public"},
            "children": [],
        }
        return Projected(node, wrapped.start_byte, wrapped.end_byte)

    def _synthetic_unlocated_global_nil_path(self) -> Projected:
        """Build the pin's source-free global Nil constant for Crystal::IsA."""
        return self._make(
            "Crystal::Path", None,
            {"names": ["Nil"], "global": True, "visibility": "Public"},
        )

    def _nop(self) -> Projected:
        return self._make("Crystal::Nop", None)

    def _expressions(
        self,
        children: list[Callable[[], Projected]],
        *,
        location_start_index: int = 0,
        span_override: tuple[int, int] | None = None,
    ) -> Projected:
        if len(children) == 0:
            return self._nop()
        if len(children) == 1:
            return children[0]()
        # Reserve the parent id before traversing children: the pin AST fixture
        # uses pre-order IDs. Its location is derived from the first/last child.
        node_id = self.next_id
        self.next_id += 1
        projected = [child() for child in children]
        if not 0 <= location_start_index < len(projected):
            raise ProjectionError("Expressions location anchor is outside its children")
        # Crystal's ivar-parameter shorthand assignments precede authored body
        # children in the AST, but the enclosing Expressions span still starts
        # at the authored body, not at the derived assignments.
        first = projected[location_start_index]
        last = projected[-1]
        if first.start_byte is None or last.end_byte is None:
            raise ProjectionError("non-empty Expressions has an unlocated edge")
        span = span_override or (first.start_byte, last.end_byte)
        if (
            span[0] < 0
            or span[0] > first.start_byte
            or span[1] < last.end_byte
            or span[1] > len(self.source)
        ):
            raise ProjectionError("Expressions span override must enclose its authored children")
        location, end_location, name_location = self._locs(span)
        node = {
            "id": node_id,
            "kind": "Crystal::Expressions",
            "location": location,
            "end_location": end_location,
            "name_location": name_location,
            "fields": {"keyword": "None"},
            "children": [
                {"edge": f"expressions[{index}]", "node": child.node}
                for index, child in enumerate(projected)
            ],
        }
        return Projected(node, span[0], span[1])

    def _relocated_expressions(
        self, children: list[Callable[[], Projected]], point: int
    ) -> Projected:
        """Project the empty-body IVAR shorthand wrapper relocated by Crystal's parser."""
        if not children or not 0 <= point <= len(self.source):
            raise ProjectionError("relocated Expressions requires children and an in-revision point")
        node_id = self.next_id
        self.next_id += 1
        projected = [child() for child in children]
        node = {
            "id": node_id,
            "kind": "Crystal::Expressions",
            "location": self.positions.at(point),
            "end_location": None,
            "name_location": None,
            "fields": {"keyword": "None"},
            "children": [
                {"edge": f"expressions[{index}]", "node": child.node}
                for index, child in enumerate(projected)
            ],
        }
        return Projected(node, point, point)

    def _expressions_paren(self, raw: dict[str, Any]) -> Projected:
        children = self._children(raw)
        if len(children) != 1:
            raise ProjectionError("parenthesized Expressions requires exactly one expression")
        span = self._span(raw)
        return self._make(
            "Crystal::Expressions",
            span,
            {"keyword": "Paren"},
            children=[("expressions[0]", lambda: self.emit(children[0], context="expression"))],
        )

    def _body_node(
        self,
        body: dict[str, Any],
        *,
        prefix: list[Callable[[], Projected]] | None = None,
        case_control_scope: bool = False,
        nominal_if_else_scope: bool = False,
        union_nominal_point: bool = False,
        visibility_receiver_self_result_point: bool = False,
        visibility_multiline_empty_nop_point: bool = False,
        method_ivar_assignment_scope: bool = False,
        visibility_receiver_class_variable_scope: bool = False,
        empty_typed_hash_method_owner: bool = False,
        empty_typed_array_method_owner: bool = False,
        while_statement_scope: bool = False,
    ) -> Projected:
        self._claim_ref(body)
        children = self._children(body)
        if len(children) > 1:
            raise ProjectionError("MethodBody must contain at most one body expression")
        expressions: list[Callable[[], Projected]] = list(prefix or [])
        authored_count = 0
        authored_method_body_group_span: tuple[int, int] | None = None
        if children:
            authored = children[0]
            authored_kind = self._child_kind(authored)
            if (
                authored_kind == "ExpressionsParen"
                and self.shorthand_block_schema == "receiver-shorthand-block-projection-v1"
                and self._shorthand_projection_plan is not None
                and self._shorthand_projection_plan.is_transparent_method_body_group(authored)
            ):
                authored_method_body_group_span = self._span(authored)
            visibility_class_variable_context = (
                "visibility-classvar-method-statement"
                if visibility_receiver_class_variable_scope else "method-statement"
            )
            authored_statement_context = (
                "empty-typed-hash-method-statement"
                if empty_typed_hash_method_owner else visibility_class_variable_context
            )
            if empty_typed_array_method_owner:
                authored_statement_context = (
                    "empty-typed-array-method-statement"
                    if self._empty_typed_array_route == "inventory"
                    else "method-statement"
                    if self._empty_typed_array_route == "consumer"
                    else "empty-typed-array-method-body"
                )
            if authored_kind == "Nop":
                # The candidate uses an explicit empty-body sentinel; Crystal's
                # AST body is Nop unless shorthand parameters synthesize writes.
                self._claim_ref(authored)
            elif authored_kind == "Expressions":
                self._claim_ref(authored)
                nested = self._children(authored)
                expressions.extend(
                    lambda child=child: self.emit(
                        child,
                        context=authored_statement_context,
                        case_control_scope=case_control_scope,
                        nominal_if_else_statement=nominal_if_else_scope,
                        while_statement_scope=while_statement_scope,
                    )
                    for child in nested
                )
                authored_count = len(nested)
            else:
                authored_context = (
                    "method-ivar-method-statement"
                    if method_ivar_assignment_scope and authored_kind == "CallWithBlock"
                    else authored_statement_context
                )
                expressions.append(
                    lambda: self.emit(
                        authored,
                        context=authored_context,
                        case_control_scope=case_control_scope,
                        nominal_if_else_statement=nominal_if_else_scope,
                        while_statement_scope=while_statement_scope,
                    )
                )
                authored_count = 1
        if authored_count == 0:
            if not expressions:
                if (
                    union_nominal_point
                    or visibility_receiver_self_result_point
                    or visibility_multiline_empty_nop_point
                ):
                    body_start, body_end = self._span(body)
                    if body_start != body_end:
                        if (
                            visibility_multiline_empty_nop_point
                            and not union_nominal_point
                            and not visibility_receiver_self_result_point
                        ):
                            raise ProjectionError(
                                "visibility multiline empty MethodBody point must be zero-width"
                            )
                        if visibility_receiver_self_result_point and not union_nominal_point:
                            raise ProjectionError(
                                "visibility receiver Self-result empty MethodBody point must be zero-width"
                            )
                        raise ProjectionError(
                            "union-enabled nominal empty MethodBody must own one zero-width Nop point"
                        )
                    return self._make(
                        "Crystal::Nop", (body_start, body_end), point=True
                    )
                return self._nop()
            if len(prefix or []) > 1:
                return self._relocated_expressions(expressions, self._span(body)[0])
            return self._expressions(expressions)
        return self._expressions(
            expressions,
            location_start_index=len(prefix or []),
            span_override=authored_method_body_group_span,
        )

    def _method_arg(
        self,
        raw: dict[str, Any],
        *,
        allow_generic_types: bool = False,
        allow_union_ivar_type: bool = False,
        allow_generic_ivar_types: bool = False,
        allow_multiline_typed_header: bool = False,
    ) -> Projected:
        kind = self._child_kind(raw)
        if kind not in {"MethodParameter", "InstanceVariableParameter"}:
            raise ProjectionError(f"method signature contains unsupported parameter kind {kind}")
        if (set(raw) != {"ref", "kind", "span", "name", "name_span", "path_is_absolute", "is_struct", "is_abstract", "children"} or
                raw.get("path_is_absolute") is not False or raw.get("is_struct") is not False or raw.get("is_abstract") is not False):
            raise ProjectionError("typed method parameter carries unrelated metadata")
        name = raw.get("name")
        if not isinstance(name, str) or not name:
            raise ProjectionError("typed method parameter has no name")
        projected_name = name
        if kind == "InstanceVariableParameter" and self.shorthand_block_schema is not None:
            if self._shorthand_projection_plan is None:
                raise ProjectionError("receiver-shorthand parameter has no authenticated source-order plan")
            try:
                projected_name = self._shorthand_projection_plan.binding_plan.parameter_name(raw)
            except ValueError as error:
                raise ProjectionError(str(error)) from error
        name_span = self._span(raw, "name_span")
        parameter_children = self._children(raw)
        if kind == "MethodParameter" and (
            not parameter_children or
            (len(parameter_children) == 1 and self._child_kind(parameter_children[0]) == "ParameterDefault")
        ):
            return self._untyped_method_arg(raw, name, name_span, parameter_children)
        if len(parameter_children) not in {1, 2}:
            raise ProjectionError("typed method parameter must own one restriction and at most one default wrapper")
        restriction = parameter_children[0]
        default_wrapper = parameter_children[1] if len(parameter_children) == 2 else None
        restriction_kind = self._child_kind(restriction)
        generic_ivar_owner = (
            (
                self.method_ivar_generic_parameter_schema == "method-ivar-generic-parameter-v1"
                or self.shorthand_block_schema == "receiver-shorthand-block-projection-v1"
            )
            and allow_generic_ivar_types
            and kind == "InstanceVariableParameter"
        )
        has_generic_restriction = (
            generic_ivar_owner and self._contains_child_kind(restriction, "GenericType")
        )
        if generic_ivar_owner and default_wrapper is not None and has_generic_restriction:
            raise ProjectionError(
                "a Generic-containing instance-variable parameter restriction cannot have a default"
            )
        generic_ivar_parameter_type = (
            generic_ivar_owner and default_wrapper is None and has_generic_restriction
        )
        self_parameter = kind == "MethodParameter" and restriction_kind == "SelfType"
        allowed_restriction_kinds = {"Path", "NilableType"}
        if allow_generic_types and kind == "MethodParameter":
            allowed_restriction_kinds.add("GenericType")
        if generic_ivar_parameter_type:
            allowed_restriction_kinds.add("GenericType")
        union_ivar_parameter = (
            self.union_type_schema == "union-type-v1"
            and allow_union_ivar_type
            and kind == "InstanceVariableParameter"
            and default_wrapper is None
            and not generic_ivar_parameter_type
        )
        if union_ivar_parameter:
            allowed_restriction_kinds.update({"UnionType", "GroupedType"})
        if restriction_kind not in allowed_restriction_kinds and not self_parameter:
            raise ProjectionError("typed method parameter requires an admitted type restriction, or direct MethodParameter Self")
        start, parameter_end = self._span(raw)
        restriction_start, restriction_end = self._span(restriction)
        if name_span[0] != start:
            raise ProjectionError("method parameter location must start at its authored name token")
        expected_parameter_end = restriction_end
        default_rhs: dict[str, Any] | None = None
        if default_wrapper is not None:
            self._claim_ref(default_wrapper)
            wrapper_children = self._children(default_wrapper)
            common_wrapper_fields = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
            if (set(default_wrapper) != common_wrapper_fields or self._child_kind(default_wrapper) != "ParameterDefault" or
                    default_wrapper.get("path_is_absolute") is not False or default_wrapper.get("is_struct") is not False or
                    default_wrapper.get("is_abstract") is not False or len(wrapper_children) != 1):
                raise ProjectionError("ParameterDefault must be a payload-free one-expression wrapper")
            default_rhs = wrapper_children[0]
            default_start, default_end = self._span(default_wrapper)
            rhs_start, rhs_end = self._span(default_rhs)
            if (default_start < restriction_end or default_end != rhs_end or rhs_start <= default_start or
                    default_start >= default_end or self.source[default_start : default_start + 1] != b"=" or
                    any(byte not in (0x20, 0x09) for byte in self.source[default_start + 1 : rhs_start]) or
                    b"\n" in self.source[default_start:default_end] or b"\r" in self.source[default_start:default_end]):
                raise ProjectionError("ParameterDefault must own one same-line RHS after its exact equals and horizontal gap")
            if self._skip_method_header_trivia(restriction_end, default_start) != default_start:
                raise ProjectionError("ParameterDefault equals must follow only existing method-header trivia")
            expected_parameter_end = default_end
        if parameter_end != expected_parameter_end or name_span[1] > restriction_start:
            if default_wrapper is None:
                raise ProjectionError("method parameter span must cover its complete name, colon, and restriction")
            raise ProjectionError("method parameter span must cover its complete name, colon, restriction, and optional default")
        colon = self._skip_method_header_trivia(name_span[1], restriction_start)
        if colon is None or colon >= restriction_start or self.source[colon : colon + 1] != b":":
            raise ProjectionError("method parameter must have a source-owned colon before its restriction")
        if not self._method_header_gap_only(colon + 1, restriction_start, allow_lf=allow_multiline_typed_header):
            raise ProjectionError("method parameter colon must be followed only by horizontal space or admitted LF trivia")
        if kind == "InstanceVariableParameter":
            token = self.source[name_span[0] : name_span[1]].decode("utf-8")
            if token != "@" + name:
                raise ProjectionError("instance-variable parameter name does not match its authored token")
        else:
            token = self.source[name_span[0] : name_span[1]].decode("utf-8")
            if token != name:
                raise ProjectionError("method parameter name does not match its authored token")
        generic_parameter_type = allow_generic_types and kind == "MethodParameter"
        union_method_generic_root = (
            self.union_type_schema == "union-type-v1"
            and allow_generic_types
            and kind == "MethodParameter"
            and _generic_root_after_nilable_wrappers(self, restriction)
            and default_wrapper is None
        )
        if self_parameter:
            restriction_context = "self-parameter"
        elif union_ivar_parameter:
            restriction_context = "union-ivar-parameter"
        elif generic_ivar_parameter_type:
            # Reuse the existing generic type grammar recursively. This context
            # admits only Path/GenericType/NilableType children; it does not
            # carry Union/Grouped/Self ownership into Generic arguments.
            restriction_context = "method-type"
        elif union_method_generic_root:
            restriction_context = "union-method-generic-root"
        else:
            restriction_context = "method-type" if generic_parameter_type else "type"
        arg_children: list[tuple[str, Callable[[], Projected]]] = []
        if default_wrapper is not None:
            if default_rhs is None:
                raise ProjectionError("ParameterDefault omitted its expression")
            arg_children.append(("default_value", lambda: self.emit(default_rhs, context="expression")))
        arg_children.append(("restriction", lambda: self.emit(restriction, context=restriction_context)))
        return self._make(
            "Crystal::Arg",
            (start, start),
            {
                "name": projected_name,
                "external_name": name,
                "has_annotations": False,
                "has_default_value": default_wrapper is not None,
                "has_restriction": True,
            },
            point=True,
            children=arg_children,
        )

    def _untyped_method_arg(
        self,
        raw: dict[str, Any],
        name: str,
        name_span: tuple[int, int],
        parameter_children: list[dict[str, Any]],
    ) -> Projected:
        """Project the measured ordinary MethodParameter form without a restriction."""
        start, parameter_end = self._span(raw)
        name_start, name_end = name_span
        if not self._valid_identifier_spelling(name):
            raise ProjectionError("untyped method parameter name must use valid identifier spelling")
        if name_start != start or name_end <= name_start or self.source[name_start:name_end] != name.encode("utf-8"):
            raise ProjectionError("untyped method parameter name_span must own its exact authored identifier")

        default_wrapper = parameter_children[0] if parameter_children else None
        default_rhs: dict[str, Any] | None = None
        expected_end = name_end
        if default_wrapper is not None:
            self._claim_ref(default_wrapper)
            wrapper_children = self._children(default_wrapper)
            common_wrapper_fields = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
            if (set(default_wrapper) != common_wrapper_fields or self._child_kind(default_wrapper) != "ParameterDefault" or
                    default_wrapper.get("path_is_absolute") is not False or default_wrapper.get("is_struct") is not False or
                    default_wrapper.get("is_abstract") is not False or len(wrapper_children) != 1):
                raise ProjectionError("ParameterDefault must be a payload-free one-expression wrapper")
            default_rhs = wrapper_children[0]
            default_start, default_end = self._span(default_wrapper)
            rhs_start, rhs_end = self._span(default_rhs)
            if (default_start < name_end or default_end != rhs_end or rhs_start <= default_start or
                    default_start >= default_end or self.source[default_start:default_start + 1] != b"=" or
                    any(byte not in (0x20, 0x09) for byte in self.source[default_start + 1:rhs_start]) or
                    b"\n" in self.source[default_start:default_end] or b"\r" in self.source[default_start:default_end]):
                raise ProjectionError("ParameterDefault must own one same-line RHS after its exact equals and horizontal gap")
            if self._skip_method_header_trivia(name_end, default_start) != default_start:
                raise ProjectionError("ParameterDefault equals must follow only existing method-header trivia")
            expected_end = default_end

        if parameter_end != expected_end:
            raise ProjectionError("untyped method parameter span must cover exactly its name and optional default")
        delimiter = self._skip_method_header_trivia(parameter_end, len(self.source))
        if delimiter is None or delimiter >= len(self.source) or self.source[delimiter] not in (0x2C, 0x29):
            raise ProjectionError("untyped method parameter must be followed only by a comma or closing parenthesis")

        arg_children: list[tuple[str, Callable[[], Projected]]] = []
        if default_wrapper is not None:
            if default_rhs is None:
                raise ProjectionError("ParameterDefault omitted its expression")
            arg_children.append(("default_value", lambda: self.emit(default_rhs, context="expression")))
        return self._make(
            "Crystal::Arg",
            (start, start),
            {
                "name": name,
                "external_name": name,
                "has_annotations": False,
                "has_default_value": default_wrapper is not None,
                "has_restriction": False,
            },
            point=True,
            children=arg_children,
        )

    def _function_arg(self, raw: dict[str, Any]) -> Projected:
        if self._child_kind(raw) != "Parameter":
            raise ProjectionError("function signature contains a non-Parameter before its result type")
        if (set(raw) != {"ref", "kind", "span", "name", "name_span", "path_is_absolute", "is_struct", "is_abstract", "children"} or
                raw.get("path_is_absolute") is not False or raw.get("is_struct") is not False or raw.get("is_abstract") is not False):
            raise ProjectionError("function Parameter carries unrelated metadata")
        name = raw.get("name")
        if not isinstance(name, str) or not name:
            raise ProjectionError("function Parameter has no name")
        name_span = self._span(raw, "name_span")
        restriction = self._children(raw)
        union_function_parameter = self.union_type_schema == "union-type-v1"
        admitted_restrictions = {"Path", "NilableType"}
        if union_function_parameter:
            admitted_restrictions.update({"UnionType", "GroupedType"})
        if len(restriction) != 1 or self._child_kind(restriction[0]) not in admitted_restrictions:
            raise ProjectionError("function Parameter must own exactly one Path/NilableType restriction")
        start, parameter_end = self._span(raw)
        restriction_start, restriction_end = self._span(restriction[0])
        if name_span[0] != start or parameter_end != restriction_end or name_span[1] > restriction_start:
            raise ProjectionError("function Parameter span must cover its name, colon, and complete restriction")
        if self.source[name_span[0] : name_span[1]] != name.encode("utf-8"):
            raise ProjectionError("function Parameter name does not match its authored token")
        colon = self._skip_method_header_trivia(name_span[1], restriction_start)
        if colon is None or colon >= restriction_start or self.source[colon : colon + 1] != b":":
            raise ProjectionError("function Parameter must have a source-owned colon before its restriction")
        if self._skip_syntax_trivia(colon + 1, restriction_start) != restriction_start:
            raise ProjectionError("function Parameter colon must be followed only by admitted signature trivia")
        return self._make(
            "Crystal::Arg",
            (start, start),
            {
                "name": name,
                "external_name": name,
                "has_annotations": False,
                "has_default_value": False,
                "has_restriction": True,
            },
            point=True,
            children=[(
                "restriction",
                lambda: self.emit(
                    restriction[0],
                    context="union-function-parameter" if union_function_parameter else "type",
                ),
            )],
        )

    def _shorthand_assignment(
        self,
        raw: dict[str, Any],
        *,
        assignment_point: int | None = None,
    ) -> Projected:
        name = raw.get("name")
        if not isinstance(name, str) or not name:
            raise ProjectionError("instance-variable parameter has no name")
        start, _ = self._span(raw)
        anchor = self._span(raw, "name_span")[0]
        if anchor != start:
            raise ProjectionError("shorthand assignment anchor must be its parameter's authored start")
        point = anchor if assignment_point is None else assignment_point
        if not 0 <= point <= len(self.source):
            raise ProjectionError("shorthand assignment point is outside its source revision")
        target_name = "@" + name
        value_name = name
        if self.shorthand_block_schema is not None:
            if self._shorthand_projection_plan is None:
                raise ProjectionError("receiver-shorthand assignment has no authenticated source-order plan")
            try:
                value_name = self._shorthand_projection_plan.binding_plan.parameter_name(raw)
            except ValueError as error:
                raise ProjectionError(str(error)) from error
        projected = self._make(
            "Crystal::Assign",
            (point, point),
            {"has_doc": False},
            point=True,
            children=[
                ("target", lambda: self._make("Crystal::InstanceVar", (anchor, anchor), {"name": target_name}, point=True)),
                ("value", lambda: self._make("Crystal::Var", (anchor, anchor), {"name": value_name, "has_doc": False}, point=True)),
            ],
        )
        children = projected.node["children"]
        self.derived.append({
            "kind": "instance-variable-parameter-assignment",
            "parameter_ref": raw["ref"],
            "authored_name_span": list(self._span(raw, "name_span")),
            "byte_anchor": anchor,
            "point_locations": True,
            "pin_node_ids": {
                "assign": projected.node["id"],
                "instance_variable": children[0]["node"]["id"],
                "value_var": children[1]["node"]["id"],
            },
        })
        return projected

    def _sets_parser_special_flag(self, raw: dict[str, Any], name: str) -> bool:
        kind = self._child_kind(raw)
        if kind == "Var" and raw.get("name") == name:
            # Crystal sets these flags in parse_var_or_call before deciding
            # whether the identifier is a local Var or a zero-argument Call,
            # except when the identifier is immediately used as the left side
            # of a unary/binary +/- expression.
            _, end = self._span(raw)
            cursor = end
            while cursor < len(self.source) and self.source[cursor] in b" \t\n\r\v\f":
                cursor += 1
            return cursor >= len(self.source) or self.source[cursor] not in (ord("+"), ord("-"))
        if kind == "Call" and raw.get("name") == name:
            form = raw.get("call_form")
            if form in {"Implicit", "ParenthesizedDirect", "ImplicitArguments"}:
                return True
            if form not in {"Receiver", "ReceiverParenthesized", "Operator"}:
                raise ProjectionError(f"special-name Call has unsupported call form {form!r}")
            # Receiver method names do not pass through parse_var_or_call;
            # still inspect their receiver/arguments for independent direct
            # special calls or bound Vars.
        return any(self._sets_parser_special_flag(child, name) for child in self._children(raw))

    def _method(
        self,
        raw: dict[str, Any],
        *,
        allow_self_parameters: bool,
        allow_nominal_if_else: bool = False,
        allow_generic_types: bool = False,
        allow_generic_parameter_types: bool | None = None,
        allow_generic_result_types: bool | None = None,
        allow_union_composition: bool = False,
        allow_union_method_result: bool = False,
        allow_union_empty_nop_point: bool | None = None,
        allow_multiline_typed_header: bool = False,
        allow_case_control: bool = False,
        allow_method_ivar_assignment: bool = False,
        allow_generic_ivar_types: bool = False,
        allow_visibility_receiver_self_result_point: bool = False,
        allow_visibility_receiver_class_variable: bool = False,
        allow_visibility_multiline_empty_nop_point: bool = False,
        visibility_multiline_context: str | None = None,
        empty_typed_hash_method_owner: bool = False,
        empty_typed_array_method_owner: bool = False,
    ) -> Projected:
        if allow_visibility_receiver_class_variable:
            owner = self._active_visibility_receiver_class_variable_owner
            authenticates_method = getattr(owner, "authenticates_method", None)
            if (
                self.visibility_receiver_class_variable_schema != "visibility-receiver-class-variable-v1"
                or owner is None
                or not callable(authenticates_method)
                or not authenticates_method(raw)
            ):
                raise ProjectionError(
                    "visible ClassVariable body requires the active certificate for this exact wrapper and MethodDef"
                )
        children = self._children(raw)
        has_receiver = len(children) == 3 and self._child_kind(children[0]) == "MethodSelfReceiver"
        generic_parameter_types_in_method = (
            allow_generic_types
            if allow_generic_parameter_types is None
            else allow_generic_parameter_types
        ) and not has_receiver
        generic_result_types_in_method = (
            allow_generic_types
            if allow_generic_result_types is None
            else allow_generic_result_types
        ) and not has_receiver
        if allow_union_method_result and (
            self.union_type_schema != "union-type-v1"
            or self.ast_field_schema != "generic-types-v2"
        ):
            raise ProjectionError(
                "method result UnionType requires the exact union-type-v1/generic-types-v2 profile"
            )
        signature_index = 1 if has_receiver else 0
        body_index = signature_index + 1
        if len(children) != (3 if has_receiver else 2) or self._child_kind(children[signature_index]) != "MethodSignature" or self._child_kind(children[body_index]) != "MethodBody":
            raise ProjectionError("MethodDef requires [MethodSignature, MethodBody] or [MethodSelfReceiver, MethodSignature, MethodBody]")
        receiver = children[0] if has_receiver else None
        signature = children[signature_index]
        self._claim_ref(signature)
        signature_children = self._children(signature)
        name = raw.get("name")
        name_span = self._span(raw, "name_span")
        if not isinstance(name, str):
            raise ProjectionError("MethodDef has no name")
        name_start, name_end = name_span
        method_start, _method_end = self._span(raw)
        if (not self._valid_method_name(name) or name_start < method_start + 3 or name_end <= name_start or
                name_end > self._span(signature)[0] or self.source[name_start:name_end] != name.encode("utf-8")):
            raise ProjectionError("MethodDef name_span must cover its complete authored identifier or supported operator")
        signature_start, signature_end = self._span(signature)
        receiver_parenthesized = False
        if has_receiver:
            if not self._method_header_gap_only(name_end, signature_start, allow_lf=False):
                raise ProjectionError("receiver MethodDef name must be followed by only horizontal space before its signature")
            signature_token = self.source[signature_start : signature_start + 1]
            receiver_parenthesized = signature_token == b"("
            if signature_start >= signature_end or signature_token not in {b":", b"("}:
                raise ProjectionError("receiver MethodDef requires its existing result form or a parenthesized parameter list")
        params: list[dict[str, Any]] = []
        signature_entries: list[dict[str, Any]] = []
        marker_entry: dict[str, Any] | None = None
        marker_index: int | None = None
        return_type: dict[str, Any] | None = None
        for item in signature_children:
            kind = self._child_kind(item)
            if kind in {"MethodParameter", "InstanceVariableParameter"}:
                if return_type is not None or (has_receiver and (not receiver_parenthesized or kind != "MethodParameter")):
                    raise ProjectionError("method parameter follows its result Path")
                if has_receiver:
                    parameter_children = self._children(item)
                    if (len(parameter_children) != 1 or
                            self._child_kind(parameter_children[0]) not in {"Path", "NilableType"}):
                        raise ProjectionError("receiver parameters require one typed ordinary Path/Nilable restriction")
                self._claim_ref(item)
                params.append(item)
                signature_entries.append(item)
            elif kind == "MethodKeywordSeparator":
                if (
                    self.method_keyword_separator_schema != "method-keyword-separator-v1"
                    or has_receiver
                    or return_type is not None
                    or marker_entry is not None
                ):
                    raise ProjectionError("MethodKeywordSeparator requires one selected receiver-free parameter corridor")
                marker_module = _method_keyword_separator_module()
                try:
                    marker_module.validate_candidate_marker(self.source, item)
                except marker_module.MethodKeywordSeparatorProjectionError as error:
                    raise ProjectionError(str(error)) from error
                self._claim_ref(item)
                marker_entry = item
                marker_index = len(signature_entries)
                signature_entries.append(item)
                self._method_keyword_separator_markers_projected += 1
            elif (kind in {"Path", "NilableType", "SelfType"} or
                  (kind == "UnionType" and allow_union_method_result and not has_receiver) or
                  (generic_result_types_in_method and kind == "GenericType")) and return_type is None:
                return_type = item
            else:
                raise ProjectionError(f"unsupported method signature child {kind}")
        if has_receiver:
            if return_type is None or self._child_kind(return_type) not in {"Path", "NilableType", "SelfType"}:
                raise ProjectionError("receiver MethodDef requires one result Path, NilableType, or SelfType")
            if self._span(return_type)[1] != signature_end:
                raise ProjectionError("receiver MethodDef result must end at its signature boundary")
            if not receiver_parenthesized and params:
                raise ProjectionError("receiver colon-only result form cannot contain parameters")
        if marker_entry is not None and (
            marker_index is None or marker_index >= len(signature_entries) - 1 or not params
        ):
            raise ProjectionError("MethodKeywordSeparator must precede at least one named parameter")

        def parameter_default_wrapper(parameter: dict[str, Any]) -> dict[str, Any] | None:
            parameter_children = self._children(parameter)
            if len(parameter_children) == 1 and self._child_kind(parameter_children[0]) == "ParameterDefault":
                return parameter_children[0]
            if len(parameter_children) == 2 and self._child_kind(parameter_children[1]) == "ParameterDefault":
                return parameter_children[1]
            return None

        has_parameter_default = any(parameter_default_wrapper(parameter) is not None for parameter in params)
        signature_has_line_terminator = (
            b"\n" in self.source[signature_start:signature_end] or
            b"\r" in self.source[signature_start:signature_end]
        )
        if has_parameter_default and signature_has_line_terminator and not allow_multiline_typed_header:
            raise ProjectionError("a default-containing method signature cannot contain CR or LF")

        has_untyped_method_parameter = any(
            self._child_kind(parameter) == "MethodParameter" and (
                not self._children(parameter) or
                (len(self._children(parameter)) == 1 and
                 self._child_kind(self._children(parameter)[0]) == "ParameterDefault")
            )
            for parameter in params
        )
        if marker_entry is not None and has_untyped_method_parameter:
            raise ProjectionError("MethodKeywordSeparator requires typed parameters on both sides")
        if has_untyped_method_parameter and signature_has_line_terminator:
            raise ProjectionError("an untyped method signature cannot contain CR or LF")

        has_instance_variable_method_parameter = any(
            self._child_kind(parameter) == "InstanceVariableParameter" for parameter in params
        )
        if has_instance_variable_method_parameter and signature_has_line_terminator and not allow_multiline_typed_header:
            raise ProjectionError("an instance-variable method parameter signature cannot contain CR or LF")

        if has_receiver and (has_parameter_default or has_untyped_method_parameter or
                             any(self._child_kind(parameter) == "InstanceVariableParameter" for parameter in params)):
            raise ProjectionError("receiver methods require typed ordinary parameters without defaults")

        parenthesized = self.source[signature_start:signature_start + 1] == b"("
        if parenthesized:
            _closing_start, closing_end = self._method_parameter_list_end(
                signature_start,
                signature_end,
                signature_entries,
                allow_lf=allow_multiline_typed_header,
            )
            if return_type is None:
                if has_receiver or closing_end != signature_end:
                    raise ProjectionError("receiver parameter lists require a result, and ordinary lists end at their closing parenthesis")
            else:
                result_start, result_end = self._span(return_type)
                colon = self._skip_method_header_horizontal(closing_end, result_start)
                if (colon is None or colon >= result_start or self.source[colon:colon + 1] != b":" or
                        not self._method_header_gap_only(colon + 1, result_start, allow_lf=False) or
                        result_end != signature_end):
                    raise ProjectionError("parenthesized method result requires its exact same-line colon and type span")
        elif return_type is not None:
            result_start, result_end = self._span(return_type)
            colon = signature_start
            if (self.source[colon:colon + 1] != b":" or result_end != signature_end or
                    not self._method_header_gap_only(colon + 1, result_start, allow_lf=False)):
                raise ProjectionError("colon-form method result must own its exact colon and type span")
        elif signature_start != signature_end:
            raise ProjectionError("method signature without parameters or a result must be empty")

        saw_default = False
        after_keyword_separator = False
        for entry in signature_entries:
            if entry is marker_entry:
                after_keyword_separator = True
                continue
            has_default = parameter_default_wrapper(entry) is not None
            if not after_keyword_separator and saw_default and not has_default:
                raise ProjectionError("a required method parameter cannot follow a parameter default")
            saw_default = saw_default or has_default

        parameter_emitters: list[Callable[[], Projected]] = []
        for entry in signature_entries:
            if entry is marker_entry:
                assert marker_entry is not None
                marker_start, marker_end = self._span(marker_entry)
                parameter_emitters.append(
                    lambda marker_start=marker_start, marker_end=marker_end: self._make(
                        "Crystal::Arg",
                        (marker_start, marker_end),
                        {
                            "name": "",
                            "external_name": "",
                            "has_default_value": False,
                            "has_restriction": False,
                            "has_annotations": False,
                        },
                        point=True,
                    )
                )
            else:
                parameter_emitters.append(
                    lambda parameter=entry: self._method_arg(
                        parameter,
                        allow_generic_types=(
                            generic_parameter_types_in_method
                            and self._child_kind(parameter) == "MethodParameter"
                        ),
                        allow_union_ivar_type=allow_union_composition and not has_receiver,
                        allow_generic_ivar_types=allow_generic_ivar_types and not has_receiver,
                        allow_multiline_typed_header=allow_multiline_typed_header,
                    )
                )
        for parameter in params:
            if any(self._child_kind(child) == "SelfType" for child in self._children(parameter)) and not allow_self_parameters:
                raise ProjectionError("Self parameter requires a direct nominal MethodDef owner")
        edges: list[tuple[str, Callable[[], Projected]]] = []
        if receiver is not None:
            edges.append(("receiver", lambda: self.emit(receiver, context="method-receiver")))
        edges.extend((f"args[{index}]", emitter) for index, emitter in enumerate(parameter_emitters))
        if return_type is not None:
            if has_receiver and self._child_kind(return_type) == "SelfType":
                result_context = "receiver-result"
            elif self._child_kind(return_type) == "SelfType":
                result_context = "method-result"
            elif self._child_kind(return_type) == "UnionType":
                result_context = "union-method-result"
            else:
                result_context = "method-type" if generic_result_types_in_method else "type"
            edges.append(("return_type", lambda: self.emit(return_type, context=result_context)))
        synthetic = [
            lambda parameter=parameter: self._shorthand_assignment(parameter)
            for parameter in params
            if self._child_kind(parameter) == "InstanceVariableParameter"
        ]
        method_body = children[body_index]
        body_children = self._children(method_body)
        empty_body = not body_children or (len(body_children) == 1 and self._child_kind(body_children[0]) == "Nop")
        if empty_body and len(synthetic) == 1:
            body_point = self._span(method_body)[0]
            synthetic = [
                lambda parameter=parameter, body_point=body_point: self._shorthand_assignment(
                    parameter, assignment_point=body_point
                )
                for parameter in params
                if self._child_kind(parameter) == "InstanceVariableParameter"
            ]
        union_empty_nop_enabled = (
            allow_union_composition
            if allow_union_empty_nop_point is None
            else allow_union_empty_nop_point
        ) or (
            allow_union_method_result
            and return_type is not None
            and self._child_kind(return_type) == "UnionType"
        )
        union_empty_nop_point = (
            self.union_type_schema == "union-type-v1"
            and union_empty_nop_enabled
            and not has_receiver
            and not synthetic
            and empty_body
        )
        visibility_receiver_self_result_empty_nop_point = (
            allow_visibility_receiver_self_result_point
            and (
                self.visibility_receiver_method_schema == "visibility-receiver-method-v1" or
                self.visibility_receiver_class_variable_schema == "visibility-receiver-class-variable-v1"
            )
            and has_receiver
            and return_type is not None
            and self._child_kind(return_type) == "SelfType"
            and not params
            and not synthetic
            and empty_body
        )
        visibility_multiline_empty_nop_point = (
            allow_visibility_multiline_empty_nop_point
            and self.visibility_multiline_signature_schema == _VISIBILITY_MULTILINE_SIGNATURE_SCHEMA
            and not has_receiver
            and not synthetic
            and empty_body
        )
        if visibility_multiline_empty_nop_point:
            if visibility_multiline_context not in {"nominal", "visibility-multiline-method"}:
                raise ProjectionError(
                    "visibility multiline empty MethodBody point has no admitted nominal owner context"
                )
            _authenticate_visibility_multiline_empty_method_body(
                self, raw, visibility_multiline_context
            )
        method_ivar_assignment_scope = (
            self.method_ivar_assignment_schema == "method-ivar-assignment-v1"
            and allow_method_ivar_assignment
            and not has_receiver
            and not synthetic
            and len(body_children) == 1
            and self._child_kind(body_children[0]) == "CallWithBlock"
        )
        if (
            union_empty_nop_point
            or visibility_receiver_self_result_empty_nop_point
            or visibility_multiline_empty_nop_point
        ):
            body_start, body_end = self._span(method_body)
            method_start, method_end = self._span(raw)
            closing_start, closing_end = self._span(raw, "end_span")
            nop_span_agrees = (
                not body_children
                or self._span(body_children[0]) == (body_start, body_end)
            )
            if (
                body_start != body_end
                or not nop_span_agrees
                or body_start != closing_start
                or not method_start <= signature_end <= body_start < closing_end == method_end
                or closing_end - closing_start != 3
                or self.source[closing_start:closing_end] != b"end"
            ):
                if visibility_multiline_empty_nop_point and not (
                    union_empty_nop_point or visibility_receiver_self_result_empty_nop_point
                ):
                    raise ProjectionError(
                        "visibility multiline empty MethodBody point must coincide with its authored closing end token"
                    )
                if visibility_receiver_self_result_empty_nop_point and not union_empty_nop_point:
                    raise ProjectionError(
                        "visibility receiver Self-result empty MethodBody point must coincide with its authored closing end token"
                    )
                raise ProjectionError(
                    "union-enabled nominal empty MethodBody point must coincide with its authored closing end token"
                )
        def default_sets_flag(name: str) -> bool:
            for parameter in params:
                wrapper = parameter_default_wrapper(parameter)
                if wrapper is not None:
                    wrapper_children = self._children(wrapper)
                    if len(wrapper_children) == 1 and self._sets_parser_special_flag(wrapper_children[0], name):
                        return True
            return False

        special_call_flags = {
            "calls_super": default_sets_flag("super") or self._sets_parser_special_flag(method_body, "super"),
            "calls_initialize": default_sets_flag("initialize") or self._sets_parser_special_flag(method_body, "initialize"),
            "calls_previous_def": default_sets_flag("previous_def") or self._sets_parser_special_flag(method_body, "previous_def"),
        }
        edges.append((
            "body",
            lambda: self._body_node(
                children[body_index],
                prefix=synthetic,
                case_control_scope=(
                    self.case_control_schema == "case-when-control-full-ast-v1"
                    and allow_case_control
                    and not has_receiver
                ),
                nominal_if_else_scope=allow_nominal_if_else,
                union_nominal_point=(
                    union_empty_nop_point
                ),
                visibility_receiver_self_result_point=(
                    visibility_receiver_self_result_empty_nop_point
                ),
                visibility_multiline_empty_nop_point=(
                    visibility_multiline_empty_nop_point
                ),
                method_ivar_assignment_scope=method_ivar_assignment_scope,
                visibility_receiver_class_variable_scope=(
                    self.visibility_receiver_class_variable_schema == "visibility-receiver-class-variable-v1"
                    and allow_visibility_receiver_class_variable
                    and has_receiver
                ),
                empty_typed_hash_method_owner=empty_typed_hash_method_owner,
                empty_typed_array_method_owner=empty_typed_array_method_owner,
                while_statement_scope=True,
            ),
        ))
        return self._make(
            "Crystal::Def",
            self._span(raw),
            self._def_fields({
                "name": name,
                **special_call_flags,
                "has_receiver": has_receiver,
                "visibility": "Public",
                "macro_def": False,
                "abstract": False,
                "uses_block_arg": False,
                "assigns_special_var": False,
                "block_arity": None,
                "splat_index": marker_index,
            }),
            name_span=name_span,
            children=edges,
        )

    def _function(self, raw: dict[str, Any]) -> Projected:
        if (set(raw) != {"ref", "kind", "span", "name", "name_span", "path_is_absolute", "is_struct", "is_abstract", "children"} or
                raw.get("kind") != "FunctionDef" or raw.get("path_is_absolute") is not False or
                raw.get("is_struct") is not False or raw.get("is_abstract") is not False):
            raise ProjectionError("FunctionDef carries unrelated metadata or declaration flags")
        children = self._children(raw)
        if len(children) != 2 or [self._child_kind(child) for child in children] != ["FunctionSignature", "FunctionBody"]:
            raise ProjectionError("FunctionDef requires [FunctionSignature, FunctionBody]")
        signature, body = children
        common_owned_fields = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
        if (set(signature) != common_owned_fields or self._child_kind(signature) != "FunctionSignature" or
                signature.get("path_is_absolute") is not False or signature.get("is_struct") is not False or
                signature.get("is_abstract") is not False):
            raise ProjectionError("FunctionSignature carries unrelated metadata or declaration flags")
        if (set(body) != common_owned_fields or self._child_kind(body) != "FunctionBody" or
                body.get("path_is_absolute") is not False or body.get("is_struct") is not False or
                body.get("is_abstract") is not False):
            raise ProjectionError("FunctionBody carries unrelated metadata or declaration flags")
        self._claim_ref(signature)
        signature_children = self._children(signature)
        if not signature_children or self._child_kind(signature_children[-1]) not in {"Path", "NilableType"}:
            raise ProjectionError("FunctionSignature requires one final Path/NilableType result")
        if any(self._child_kind(parameter) != "Parameter" for parameter in signature_children[:-1]):
            raise ProjectionError("FunctionSignature requires ordered Parameters before its result type")
        name = raw.get("name")
        name_span = self._span(raw, "name_span")
        function_start, function_end = self._span(raw)
        signature_start, signature_end = self._span(signature)
        result_type = signature_children[-1]
        result_start, result_end = self._span(result_type)
        if (not isinstance(name, str) or not self._valid_method_name(name) or name.endswith(("?", "!")) or
                name in {"==", "!=", "<", "<=", ">", ">="} or
                name_span[0] < function_start + 3 or name_span[1] <= name_span[0] or
                self.source[name_span[0] : name_span[1]] != name.encode("utf-8") or
                self.source[function_start : function_start + 3] != b"def" or
                name_span[1] > signature_start or self._skip_method_header_trivia(name_span[1], signature_start) != signature_start or
                signature_start >= signature_end or self.source[signature_start : signature_start + 1] != b"(" or
                result_end != signature_end or function_end < 3 or self.source[function_end - 3 : function_end] != b"end" or
                result_start < signature_start):
            raise ProjectionError("FunctionDef name/signature/result/end spans do not match its owned source layout")

        parameters = signature_children[:-1]
        parameter_emitters = []
        for parameter in parameters:
            self._claim_ref(parameter)
            parameter_emitters.append(lambda parameter=parameter: self._function_arg(parameter))
        edges: list[tuple[str, Callable[[], Projected]]] = [
            (f"args[{index}]", emitter) for index, emitter in enumerate(parameter_emitters)
        ]
        edges.append(("return_type", lambda: self.emit(result_type, context="type")))
        body_flags = {
            "calls_super": self._sets_parser_special_flag(body, "super"),
            "calls_initialize": self._sets_parser_special_flag(body, "initialize"),
            "calls_previous_def": self._sets_parser_special_flag(body, "previous_def"),
        }
        edges.append(("body", lambda: self._body_node(body)))
        return self._make(
            "Crystal::Def",
            (function_start, function_end),
            self._def_fields({
                "name": name,
                **body_flags,
                "has_receiver": False,
                "visibility": "Public",
                "macro_def": False,
                "abstract": False,
                "uses_block_arg": False,
                "assigns_special_var": False,
                "block_arity": None,
                "splat_index": None,
            }),
            name_span=name_span,
            children=edges,
        )

    @staticmethod
    def _valid_identifier_spelling(name: str, *, allow_suffix: bool = True) -> bool:
        chars = list(name)
        if not chars:
            return False
        if allow_suffix and chars[-1] in {"?", "!"}:
            chars = chars[:-1]
        if not chars:
            return False
        first = chars[0]
        if not (("a" <= first <= "z") or first == "_" or ord(first) > 0x9F):
            return False
        return all(
            ("A" <= char <= "Z") or ("a" <= char <= "z") or char == "_" or
            ("0" <= char <= "9") or ord(char) > 0x9F
            for char in chars[1:]
        )

    @staticmethod
    def _valid_method_name(name: str) -> bool:
        if name in {"==", "!=", "<", "<=", ">", ">="}:
            return True
        chars = list(name)
        if chars and chars[-1] in {"?", "!"}:
            chars = chars[:-1]
        if not chars:
            return False
        first = ord(chars[0])
        if not (chars[0].islower() or chars[0] == "_" or first > 0x9F):
            return False
        return all(
            ("A" <= char <= "Z") or ("a" <= char <= "z") or char == "_" or
            ("0" <= char <= "9") or ord(char) > 0x9F
            for char in chars[1:]
        )

    @staticmethod
    def _valid_instance_variable_spelling(name: str) -> bool:
        if not name.startswith("@") or len(name) <= 1:
            return False
        chars = list(name[1:])
        first = ord(chars[0])
        if not (chars[0].islower() or chars[0] == "_" or first > 0x9F):
            return False
        return all(
            ("A" <= char <= "Z") or ("a" <= char <= "z") or char == "_" or
            ("0" <= char <= "9") or ord(char) > 0x9F
            for char in chars[1:]
        )

    def _valid_receiver_instance_variable_layout(
        self, receiver_span: tuple[int, int], name_span: tuple[int, int]
    ) -> bool:
        receiver_end = receiver_span[1]
        name_start = name_span[0]
        if receiver_span[0] >= receiver_end or receiver_end >= name_start:
            return False
        dot = receiver_end
        while dot < name_start and self.source[dot] in (0x20, 0x09):
            dot += 1
        if dot >= name_start or self.source[dot] != 0x2E:
            return False
        dot += 1
        while dot < name_start and self.source[dot] in (0x20, 0x09):
            dot += 1
        return dot == name_start

    @staticmethod
    def _exact_leaf_metadata(raw: dict[str, Any], kind: str) -> bool:
        return (
            set(raw) == {"ref", "kind", "span", "value", "path_is_absolute", "is_struct", "is_abstract", "children"}
            and raw.get("kind") == kind
            and raw.get("path_is_absolute") is False
            and raw.get("is_struct") is False
            and raw.get("is_abstract") is False
            and isinstance(raw.get("value"), str)
            and not raw.get("children")
        )

    def _has_direct_class_variable_op_assignment(self, body: dict[str, Any]) -> bool:
        body_children = self._children(body)
        if not body_children:
            return False
        authored = body_children[0]
        statements = self._children(authored) if self._child_kind(authored) == "Expressions" else [authored]

        def is_op_assign(node: dict[str, Any]) -> bool:
            if self._child_kind(node) != "OpAssign":
                return False
            children = self._children(node)
            return len(children) == 2 and self._child_kind(children[0]) == "ClassVariable"

        def has_block_write(statement: dict[str, Any], *, allow_block: bool) -> bool:
            kind = self._child_kind(statement)
            children = self._children(statement)
            if is_op_assign(statement):
                return True
            if kind == "Assign" and len(children) == 2 and self._child_kind(children[0]) == "Var":
                value = children[1]
                if is_op_assign(value):
                    return True
                return self._child_kind(value) == "CallWithBlock" and has_block_write(value, allow_block=True)
            if kind == "CallWithBlock" and allow_block and len(children) == 2 and self._child_kind(children[1]) == "Block":
                block_children = self._children(children[1])
                if len(block_children) != 1:
                    return False
                authored_block = block_children[0]
                block_statements = (
                    self._children(authored_block)
                    if self._child_kind(authored_block) == "Expressions"
                    else [authored_block]
                )
                return any(has_block_write(item, allow_block=True) for item in block_statements)
            return False

        return any(has_block_write(statement, allow_block=True) for statement in statements)

    def _ensure_tuple_source_index(self) -> tuple[Any, Any]:
        tuple_module = _tuple_literal_projection_module()
        if self._tuple_source_index is None:
            try:
                self._tuple_source_index = tuple_module.TupleLiteralSourceIndex(self.source)
            except tuple_module.TupleLiteralProjectionError as error:
                raise ProjectionError(str(error)) from error
        return tuple_module, self._tuple_source_index

    def emit(
        self,
        raw: dict[str, Any],
        *,
        context: str = "expression",
        case_control_scope: bool = False,
        nominal_if_else_statement: bool = False,
        postfix_parent: dict[str, Any] | None = None,
        receiver_brace_fact: Any | None = None,
        empty_hash_assignment: dict[str, Any] | None = None,
        while_statement_scope: bool = False,
    ) -> Projected:
        if not isinstance(raw, dict):
            raise ProjectionError("candidate node must be an object")
        if self._active_projection_root is None:
            # A direct emitter call has no complete-root source certificate.
            # Clear any stale plan defensively before processing its node.
            self._assignment_rhs_if_projection_plan = None
            self._named_call_arguments_projection_plan = None
            self._function_control_flow_projection_plan = None
            self._implicit_method_call_block_projection_plan = None
            named_calls = _named_call_arguments_projection_module()
            try:
                source_index = named_calls.discover_source_index(self.source)
            except named_calls.NamedCallProjectionError as error:
                raise ProjectionError(str(error)) from error
            if source_index.occurrences:
                raise ProjectionError(
                    "source-owned named-call arguments require a complete-root projection plan"
                )
            receiver_brace_module = _receiver_brace_control_module()
            try:
                has_receiver_brace_control = receiver_brace_module.source_has_receiver_brace_control(self.source)
            except receiver_brace_module.ReceiverBraceControlError as error:
                raise ProjectionError(str(error)) from error
            if has_receiver_brace_control:
                raise ProjectionError(
                    "source-authenticated postfix receiver-brace control requires complete-root projection"
                )
        raw_ref = raw.get("ref")
        if (
            self.case_control_schema == "case-when-control-full-ast-v1"
            and type(raw_ref) is int
            and raw_ref in self._case_control_body_refs
        ):
            case_control_scope = True
        kind = self._child_kind(raw)
        if (
            self.function_control_flow_schema is not None
            and self._active_projection_root is None
            and kind in {"If", "While"}
        ):
            raise ProjectionError(
                "FunctionDef If/While projection requires its complete-root source plan"
            )
        self._claim_ref(raw)
        if context == "generic-value-type-argument":
            plan = self._generic_value_projection_plan
            if (
                self.generic_value_schema != "generic-value-v1"
                or self._active_projection_root is None
                or plan is None
                or kind not in {"Path", "NilableType", "GenericType"}
                or not plan.authenticates_type_node(self._active_projection_root, raw)
            ):
                raise ProjectionError(
                    "GenericApplication type children require their exact source-authenticated type owner"
                )
        if kind == "GenericApplication":
            module = _generic_value_projection_module()
            try:
                return module.project_application(self, raw, context)
            except module.GenericValueProjectionError as error:
                raise ProjectionError(str(error)) from error
        if (
            kind == "ArrayLiteral"
            and self._empty_typed_array_route == "consumer"
            and context in {"expression", "method-statement"}
        ):
            # The consumer profile has an exact complete-root owner plan for
            # seven ordinary expression slots. Preserve the parser's existing
            # contexts and route only a certified Array node to its dedicated
            # emitter context.
            context = "empty-typed-array-consumer-slot"
        if (
            self.block_parameter_schema
            and kind != "Block"
            and ("block_parameters" in raw or "header_span" in raw)
        ):
            raise ProjectionError(
                f"{kind} cannot carry call-block-params-v1 Block metadata"
            )
        children = self._children(raw)
        span = self._span(raw)

        if kind == "TupleLiteral":
            if self.tuple_literal_schema != _TUPLE_LITERAL_SCHEMA:
                raise ProjectionError(
                    "TupleLiteral requires the explicit tuple-full-ast-v1 selector"
                )
            if self.ast_field_schema != "generic-types-v2":
                raise ProjectionError(
                    "tuple-full-ast-v1 requires the generic-types-v2 AST field schema"
                )
            tuple_module, tuple_source_index = self._ensure_tuple_source_index()
            child_spans = [self._span(child) for child in children]
            try:
                tuple_module.validate_candidate_tuple(
                    tuple_source_index,
                    raw,
                    children,
                    child_spans,
                )
            except tuple_module.TupleLiteralProjectionError as error:
                raise ProjectionError(str(error)) from error
            return self._make(
                "Crystal::TupleLiteral",
                span,
                {"elements_count": len(children)},
                children=[
                    (f"elements[{index}]", lambda child=child: self.emit(child, context="expression"))
                    for index, child in enumerate(children)
                ],
            )

        if kind == "Require":
            if (
                self.source_root_require_prefix_schema != _SOURCE_ROOT_REQUIRE_PREFIX_SCHEMA
                or context != "source-root-require"
            ):
                raise ProjectionError("Require requires its explicit direct source-root prefix selector")
            if not self._exact_leaf_metadata(raw, "Require"):
                raise ProjectionError("root Require must use the exact leaf metadata shape")
            value = raw["value"]
            if not isinstance(value, str) or not value or any(
                character in value for character in ('"', "\\", "\r", "\n", "\x00")
            ):
                raise ProjectionError("root Require value is outside the measured plain-string form")
            authored = self.source[span[0]:span[1]]
            keyword = b"require"
            if not authored.startswith(keyword):
                raise ProjectionError("root Require span must begin at the exact keyword")
            gap_end = len(keyword)
            while gap_end < len(authored) and authored[gap_end] in (0x20, 0x09):
                gap_end += 1
            if gap_end == len(keyword) or authored[gap_end:gap_end + 1] != b'"':
                raise ProjectionError("root Require keyword must have a same-line horizontal gap before its string")
            expected_source = keyword + authored[len(keyword):gap_end] + b'"' + value.encode("utf-8") + b'"'
            if authored != expected_source:
                raise ProjectionError("root Require value/span must match its exact source-owned keyword and string")
            return self._make("Crystal::Require", span, {"string": value})

        if kind in {"Break", "Next"}:
            plan = self._break_next_projection_plan
            if self.loop_transfer_schema != _LOOP_TRANSFER_SCHEMA or plan is None:
                raise ProjectionError(f"{kind} requires the complete loop-transfer owner selector")
            try:
                allowed = plan.allows(raw)
            except Exception as error:
                raise ProjectionError(f"{kind} owner plan rejected the candidate node") from error
            if not allowed:
                raise ProjectionError(f"{kind} is outside the source-authenticated transfer projection")
            if len(children) not in {0, 1}:
                raise ProjectionError(f"{kind} requires zero or one measured value child")
            transfer_children = (
                [("exp", lambda: self.emit(children[0], context="expression"))]
                if children
                else None
            )
            return self._make(f"Crystal::{kind}", span, {}, children=transfer_children)

        if kind == "ImplicitBlockReceiver":
            if (
                self.shorthand_block_schema != "receiver-shorthand-block-projection-v1"
                or self._shorthand_projection_plan is None
                or not self._shorthand_projection_plan.is_implicit_receiver(raw)
            ):
                raise ProjectionError("ImplicitBlockReceiver requires its explicit authenticated shorthand owner selector")
            try:
                internal_name = self._shorthand_projection_plan.binding_plan.receiver_name(raw)
            except ValueError as error:
                raise ProjectionError(str(error)) from error
            # Crystal creates this Var while expanding the shorthand. It has no
            # authored source location; only the candidate point proves which
            # shorthand body owns it.
            return self._make("Crystal::Var", None, {"name": internal_name, "has_doc": False})

        if kind == "ShorthandBlock":
            if (
                self.shorthand_block_schema != "receiver-shorthand-block-projection-v1"
                or self._shorthand_projection_plan is None
                or not self._shorthand_projection_plan.is_block(raw)
            ):
                raise ProjectionError("ShorthandBlock requires its explicit authenticated receiver-call owner selector")
            if len(children) != 1:
                raise ProjectionError("ShorthandBlock must project exactly one measured body expression")
            try:
                internal_name = self._shorthand_projection_plan.binding_plan.shorthand_name(raw)
            except ValueError as error:
                raise ProjectionError(str(error)) from error
            return self._make(
                "Crystal::Block",
                span,
                {
                    "arg_count": 1,
                    "splat_index": None,
                    "has_unpacks": False,
                    "unpack_indices": [],
                    "has_call": True,
                    "call_is_parent": True,
                },
                point=True,
                children=[
                    (
                        "args[0]",
                        lambda: self._make(
                            "Crystal::Var", None,
                            {"name": internal_name, "has_doc": False},
                        ),
                    ),
                    ("body", lambda: self.emit(children[0], context="expression")),
                ],
            )

        visibility_class_variable_contexts = {
            "visibility-classvar-method-statement": {"Assign", "CallWithBlock", "OpAssign"},
            "visibility-classvar-method-local-assign-value": {"OpAssign"},
            "visibility-classvar-block-statement": {"Assign", "CallWithBlock", "OpAssign"},
            "visibility-classvar-block-local-assign-value": {"OpAssign"},
        }
        if context in visibility_class_variable_contexts:
            if (
                self.visibility_receiver_class_variable_schema != "visibility-receiver-class-variable-v1"
                or self._active_visibility_receiver_class_variable_owner is None
                or kind not in visibility_class_variable_contexts[context]
            ):
                raise ProjectionError(
                    "ClassVariable statement context requires the exact active visible-self owner and admitted node kind"
                )

        if kind == "Nop":
            if children:
                raise ProjectionError("Nop cannot own children")
            return self._nop()
        if kind == "Expressions":
            if case_control_scope:
                return self._expressions([
                    lambda child=child: self.emit(
                        child,
                        context="method-statement",
                        case_control_scope=True,
                    )
                    for child in children
                ])
            if while_statement_scope:
                return self._expressions([
                    lambda child=child: self.emit(
                        child,
                        context="expression",
                        while_statement_scope=True,
                    )
                    for child in children
                ])
            # Only _body_node may collapse the existing method-body wrapper
            # into statement entries. Any other Expressions node is an
            # expression context and cannot carry statement-only permission.
            return self._expressions([lambda child=child: self.emit(child, context="expression") for child in children])
        if kind == "ExpressionsParen":
            if (
                self.shorthand_block_schema == "receiver-shorthand-block-projection-v1"
                and self._shorthand_projection_plan is not None
                and self._shorthand_projection_plan.is_transparent_method_body_group(raw)
            ):
                return self.emit(children[0], context=context)
            return self._expressions_paren(raw)
        if kind == "Ternary":
            if (
                self._is_a_predicate_route != "ternary-expression"
                or self.profile != _TERNARY_EXPRESSION_PROFILE
                or context not in {"expression", "method-statement"}
            ):
                raise ProjectionError("Ternary requires its exact full-AST profile and an existing expression slot")
            module = _ternary_expression_module()
            try:
                shape = module.validate_ternary_node(self.source, raw)
            except module.TernaryProjectionError as error:
                raise ProjectionError(str(error)) from error
            if (shape.start, shape.end) != span:
                raise ProjectionError("Ternary source helper returned inconsistent complete-node bounds")
            return self._make(
                "Crystal::If",
                span,
                {"else_location": None, "ternary": True},
                children=[
                    ("cond", lambda: self.emit(children[0], context="expression")),
                    ("then", lambda: self.emit(children[1], context="expression")),
                    ("else", lambda: self.emit(children[2], context="expression")),
                ],
            )
        if kind == "IsAPredicate":
            if (
                self._is_a_predicate_route not in {"is-a", "ternary-expression"}
                or self.profile not in {_IS_A_PREDICATE_PROFILE, _TERNARY_EXPRESSION_PROFILE}
                or self._active_projection_root is None
                or context not in {"expression", "method-statement"}
            ):
                raise ProjectionError(
                    "IsAPredicate requires its exact full-AST profile and active complete-root expression owner"
                )
            if self._is_a_predicate_route == "ternary-expression":
                owner_plan = self._direct_self_is_a_owner_plan
                if owner_plan is None:
                    raise ProjectionError("ternary full-AST IsAPredicate requires its active direct-self owner plan")
                if owner_plan.requires_direct_self_owner(raw, span[0], span[1]) and not owner_plan.authenticates(
                    self.source, self._active_projection_root, raw,
                ):
                    raise ProjectionError("IsAPredicate inside authored def self method lacks its exact nominal owner route")
            if self._is_a_predicate_source_index is None:
                self._is_a_predicate_source_index = _is_a_predicate_module().IsAPredicateSourceIndex(self.source)
            module = _is_a_predicate_module()
            try:
                shape = module.validate_is_a_predicate(
                    self.source,
                    raw,
                    source_index=self._is_a_predicate_source_index,
                )
            except module.IsAPredicateProjectionError as error:
                raise ProjectionError(str(error)) from error
            if shape.start != span[0] or shape.end != span[1]:
                raise ProjectionError("IsAPredicate source helper returned inconsistent complete-node bounds")
            return self._make(
                "Crystal::IsA",
                span,
                {"nil_check": False},
                children=[
                    ("obj", lambda: self.emit(shape.receiver, context="expression")),
                    ("const", lambda: self.emit(shape.type_node, context="is-a-type")),
                ],
            )
        if kind == "Case":
            if self.case_schema != "case-when-full-ast-v1":
                raise ProjectionError("candidate syntax kind Case is outside SourceSpan projection")
            if self.case_control_schema == "case-when-control-full-ast-v1":
                if not case_control_scope or context != "method-statement":
                    raise ProjectionError("Case-control projection requires an admitted direct statement owner")
                added_refs = _case_control_body_refs(raw) - self._case_control_body_refs
                self._case_control_body_refs.update(added_refs)
                try:
                    return _project_case(self, raw, context)
                finally:
                    self._case_control_body_refs.difference_update(added_refs)
            return _project_case(self, raw, context)
        if kind == "ModuleDef":
            if context != "nominal" or len(children) != 2 or [self._child_kind(c) for c in children] != ["Path", "NominalBody"]:
                raise ProjectionError("ModuleDef outside supported nominal slot or with unsupported layout")
            if (self.uses_full_ast_fields and
                    set(raw) != {"ref", "kind", "span", "end_span", "path_is_absolute", "is_struct", "is_abstract", "children"}):
                raise ProjectionError("ModuleDef carries unrelated metadata in the call-block full-AST schema")
            if (self.uses_full_ast_fields and
                    not all(raw.get(flag) is False for flag in ("path_is_absolute", "is_struct", "is_abstract"))):
                raise ProjectionError("ModuleDef flags are outside the exact call-block full-AST profile")
            if self.uses_full_ast_fields:
                self._call_block_declaration_end(raw, span)
            fields = {"type_vars": None, "splat_index": None, "visibility": "Public"}
            if self.uses_full_ast_fields and self.def_field_schema == "call-block-full-ast-v1":
                fields["has_doc"] = False
            return self._make(
                "Crystal::ModuleDef", span,
                fields,
                name_span=self._span(children[0]),
                children=[
                    ("name", lambda: self.emit(children[0], context="type")),
                    ("body", lambda: self._nominal_body(children[1])),
                ],
            )
        if kind == "ClassDef":
            if context != "nominal" or not children or self._child_kind(children[0]) != "Path" or self._child_kind(children[-1]) != "NominalBody":
                raise ProjectionError("ClassDef outside supported nominal slot or with unsupported layout")
            if (self.uses_full_ast_fields and
                    set(raw) != {"ref", "kind", "span", "end_span", "path_is_absolute", "is_struct", "is_abstract", "children"}):
                raise ProjectionError("ClassDef carries unrelated metadata in the call-block full-AST schema")
            if self.uses_full_ast_fields:
                if raw.get("path_is_absolute") is not False:
                    raise ProjectionError("ClassDef path flag is outside the exact full-AST profile")
                if self.ast_field_schema == "generic-types-v2":
                    is_struct = raw.get("is_struct")
                    is_abstract = raw.get("is_abstract")
                    if (type(is_struct) is not bool or type(is_abstract) is not bool or
                            (is_struct and is_abstract)):
                        raise ProjectionError("ClassDef struct/abstract flags are outside the exact generic-types-v2 profile")
                elif not all(raw.get(flag) is False for flag in ("is_struct", "is_abstract")):
                    raise ProjectionError("ClassDef flags are outside the exact call-block full-AST profile")
            if self.uses_full_ast_fields:
                self._call_block_declaration_end(raw, span)
            if len(children) != 2:
                raise ProjectionError("generic/superclass ClassDef is outside this exact SourceSpan grammar")
            if self.ast_field_schema == "generic-types-v2":
                abstract = raw["is_abstract"]
                struct = raw["is_struct"]
            else:
                # Preserve the pre-v2 projection's historical bool coercion.
                abstract = bool(raw.get("is_abstract"))
                struct = bool(raw.get("is_struct"))
            fields = {"type_vars": None, "splat_index": None, "abstract": abstract,
                      "struct": struct, "visibility": "Public"}
            if self.uses_full_ast_fields and self.def_field_schema == "call-block-full-ast-v1":
                fields["has_doc"] = False
            return self._make(
                "Crystal::ClassDef", span,
                fields,
                name_span=self._span(children[0]),
                children=[
                    ("name", lambda: self.emit(children[0], context="type")),
                    ("body", lambda: self._nominal_body(children[-1])),
                ],
            )
        if kind == "NominalBody":
            raise ProjectionError("NominalBody may only be collapsed by its owning ModuleDef/ClassDef")
        if kind == "Path":
            if (set(raw) != {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"} or
                    type(raw.get("path_is_absolute")) is not bool or
                    raw.get("is_struct") is not False or raw.get("is_abstract") is not False):
                raise ProjectionError("Path carries unrelated metadata or declaration flags")
            segments = children
            if not segments or any(self._child_kind(child) != "PathSegment" for child in segments):
                raise ProjectionError("Path must contain only ordered PathSegment children")
            for segment in segments:
                self._claim_ref(segment)
                if (set(segment) != {"ref", "kind", "span", "name", "path_is_absolute", "is_struct", "is_abstract", "children"} or
                        self._child_kind(segment) != "PathSegment" or segment.get("path_is_absolute") is not False or
                        segment.get("is_struct") is not False or segment.get("is_abstract") is not False or
                        self._children(segment)):
                    raise ProjectionError("PathSegment carries unrelated metadata or children")
            names = [child.get("name") for child in segments]
            if any(not isinstance(name, str) or not name for name in names):
                raise ProjectionError("PathSegment has no name")
            return self._make(
                "Crystal::Path", span,
                {"names": names, "global": bool(raw.get("path_is_absolute")), "visibility": "Public"},
            )
        if kind == "GenericType":
            expected_fields = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
            allowed_arguments = {"Path", "GenericType", "NilableType"}
            is_a_type_context = self._is_a_type_context(context)
            if is_a_type_context:
                # The measured IsA target admits a single generic layer whose
                # base and arguments are simple Paths only.
                allowed_arguments = {"Path"}
            union_generic_contexts = {
                "union-method-generic-root", "union-method-generic-argument",
                "union-getter-generic-root", "union-getter-generic-argument",
            }
            admitted_context = (
                context == "method-type" and self.ast_field_schema in {"generic-types-v1", "generic-types-v2"}
            ) or (
                context == "owner-type" and self.ast_field_schema == "generic-types-v2"
            ) or (
                context in union_generic_contexts and self.union_type_schema == "union-type-v1"
            ) or is_a_type_context or (
                context == "generic-value-type-argument"
                and self.generic_value_schema == "generic-value-v1"
                and self._generic_value_projection_plan is not None
                and self._active_projection_root is not None
                and self._generic_value_projection_plan.authenticates_type_node(
                    self._active_projection_root, raw,
                )
            )
            if (context in {"union-method-generic-root", "union-method-generic-argument"}
                    and self.union_type_schema == "union-type-v1"):
                allowed_arguments.update({"UnionType", "GroupedType"})
            elif context in {"union-getter-generic-root", "union-getter-generic-argument"}:
                allowed_arguments.add("UnionType")
            if (not admitted_context or
                    set(raw) != expected_fields or raw.get("path_is_absolute") is not False or
                    raw.get("is_struct") is not False or raw.get("is_abstract") is not False or
                    len(children) < 2 or self._child_kind(children[0]) != "Path" or
                    any(self._child_kind(child) not in allowed_arguments for child in children[1:])):
                if self.ast_field_schema == "generic-types-v1":
                    raise ProjectionError("GenericType is only admitted in the explicit nominal method-type schema with a Path base and ordered type arguments")
                raise ProjectionError("GenericType is only admitted in an exact generic method or stored-owner type slot with a Path base and ordered type arguments")
            base_span = self._span(children[0])
            argument_spans = [self._span(child) for child in children[1:]]
            if not self._valid_generic_type_layout(base_span, argument_spans, span):
                raise ProjectionError("GenericType children do not own an adjacent Path application with exact source delimiters")
            edges: list[tuple[str, Callable[[], Projected]]] = [
                ("name", lambda: self.emit(children[0], context="type")),
            ]
            if context == "union-method-generic-root":
                argument_context = "union-method-generic-argument"
            elif context == "union-getter-generic-root":
                argument_context = "union-getter-generic-argument"
            elif is_a_type_context:
                argument_context = "type"
            else:
                argument_context = context
            edges.extend(
                (
                    f"type_vars[{index}]",
                    lambda child=child: self.emit(
                        child,
                        context=(
                            "owner-type"
                            if argument_context == "union-getter-generic-argument"
                            and self._child_kind(child) == "NilableType"
                            else argument_context
                        ),
                    ),
                )
                for index, child in enumerate(children[1:])
            )
            generic_fields = {"named_args_present": False, "suffix": "None"}
            if self.shorthand_block_schema == "receiver-shorthand-block-projection-v1":
                generic_fields = {
                    "suffix": "None",
                    "has_named_args": False,
                    "type_var_count": len(children) - 1,
                }
            return self._make("Crystal::Generic", span, generic_fields, children=edges)
        if kind == "NilableType":
            expected_fields = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
            allowed_children = {"Path", "NilableType"}
            is_a_type_context = self._is_a_type_context(context)
            if is_a_type_context:
                allowed_children = {"Path"}
            if context == "method-type" and self.ast_field_schema in {"generic-types-v1", "generic-types-v2"}:
                allowed_children.add("GenericType")
            if context == "owner-type" and self.ast_field_schema == "generic-types-v2":
                allowed_children.add("GenericType")
            union_root_contexts = {
                "union-function-parameter", "union-ivar-parameter",
                "union-method-generic-root", "union-method-generic-argument",
                "union-getter-generic-root",
            }
            union_arm_contexts = {
                "union-function-parameter-arm", "union-ivar-parameter-arm",
                "union-method-generic-argument-arm", "union-getter-generic-argument-arm",
            }
            union_group_contexts = {
                "union-function-parameter-group", "union-ivar-parameter-group",
                "union-method-generic-argument-group", "union-getter-generic-argument-group",
            }
            if self.union_type_schema == "union-type-v1" and context in union_root_contexts:
                allowed_children.add("GroupedType")
                if context in {"union-method-generic-root", "union-method-generic-argument",
                               "union-getter-generic-root"}:
                    allowed_children.add("GenericType")
            if self.union_type_schema == "union-type-v1" and context in union_arm_contexts:
                allowed_children = {"Path", "NilableType", "GroupedType"}
            if self.union_type_schema == "union-type-v1" and context in union_group_contexts:
                allowed_children = {"Path", "NilableType", "GroupedType"}
            admitted_nilable_contexts = {"type", "method-type", "owner-type"}
            if (
                context == "generic-value-type-argument"
                and self.generic_value_schema == "generic-value-v1"
                and self._generic_value_projection_plan is not None
                and self._active_projection_root is not None
                and self._generic_value_projection_plan.authenticates_type_node(
                    self._active_projection_root, raw,
                )
            ):
                admitted_nilable_contexts.add("generic-value-type-argument")
                allowed_children.add("GenericType")
            if is_a_type_context:
                admitted_nilable_contexts.add("is-a-type")
            if self.union_type_schema == "union-type-v1":
                admitted_nilable_contexts.update(union_root_contexts)
                admitted_nilable_contexts.update(union_arm_contexts)
                admitted_nilable_contexts.update(union_group_contexts)
                admitted_nilable_contexts.add("union-getter-generic-argument")
            if context == "union-getter-generic-root":
                allowed_children = {"GenericType", "NilableType"}
            elif context == "union-getter-generic-argument":
                allowed_children = {"Path", "GenericType", "NilableType"}
            if (context not in admitted_nilable_contexts or set(raw) != expected_fields or raw.get("path_is_absolute") is not False or
                    raw.get("is_struct") is not False or raw.get("is_abstract") is not False or len(children) != 1 or
                    self._child_kind(children[0]) not in allowed_children):
                raise ProjectionError("NilableType requires one admitted type child and no unrelated metadata in a type slot")
            child_start, child_end = self._span(children[0])
            if (span[0] != child_start or span[1] <= child_end or span[1] > len(self.source) or
                    self.source[span[1] - 1 : span[1]] != b"?" or
                    any(byte not in (0x20, 0x09) for byte in self.source[child_end : span[1] - 1])):
                raise ProjectionError("NilableType must own its child's exact start, horizontal suffix gap, and one final ? byte")

            wrapped: Projected | None = None

            def emit_wrapped() -> Projected:
                nonlocal wrapped
                child_context = "type" if is_a_type_context else context
                if context == "union-getter-generic-argument":
                    child_context = "owner-type"
                wrapped = self.emit(children[0], context=child_context)
                return wrapped

            def emit_synthetic_nil() -> Projected:
                if wrapped is None:
                    raise ProjectionError("NilableType synthetic Nil was requested before its wrapped operand")
                return self._synthetic_nil(wrapped)

            return self._make(
                "Crystal::Union", span, {"parens": False, "singleton": False},
                children=[("types[0]", emit_wrapped), ("types[1]", emit_synthetic_nil)],
            )
        if kind == "PathSegment":
            raise ProjectionError("PathSegment may only be collapsed into its owning Path")
        if kind == "TypeDeclaration":
            target_kind = self._child_kind(children[0]) if children else None
            declared_kind = self._child_kind(children[1]) if len(children) > 1 else None
            owner_field = context == "nominal-owner-field" and target_kind == "InstanceVariable"
            owner_getter = context == "nominal-owner-getter-declaration" and target_kind == "Var"
            owner_type = self.ast_field_schema == "generic-types-v2" and (owner_field or owner_getter)
            union_getter_root = self.union_type_schema == "union-type-v1" and owner_getter
            admitted_owner_types = {"Path", "NilableType", "GenericType"} if owner_type else {"Path", "NilableType"}
            if union_getter_root:
                admitted_owner_types.add("UnionType")
            if (len(children) != 2 or target_kind not in {"Var", "InstanceVariable"} or
                    declared_kind not in admitted_owner_types):
                raise ProjectionError("TypeDeclaration requires a variable target and an admitted Path/NilableType or direct owner GenericType")
            if union_getter_root and declared_kind == "UnionType":
                type_context = "union-getter-root"
            elif union_getter_root and _generic_root_after_nilable_wrappers(self, children[1]):
                type_context = "union-getter-generic-root"
            else:
                type_context = "owner-type" if owner_type else "type"
            fields = {"has_value": False}
            if self.ast_field_schema == "generic-types-v2":
                fields["has_doc"] = False
            return self._make(
                "Crystal::TypeDeclaration", span, fields,
                children=[
                    ("var", lambda: self.emit(children[0], context="expression")),
                    ("declared_type", lambda: self.emit(children[1], context=type_context)),
                ],
            )
        if kind == "VisibilityModifier":
            hash_visibility_wrapper = False
            hash_plan = self._empty_typed_hash_projection_plan
            if (
                self._empty_typed_hash_route == "inventory"
                and hash_plan is not None
                and len(children) == 1
            ):
                try:
                    hash_visibility_wrapper = hash_plan.authenticates_visibility_wrapper(
                        self, raw, children[0]
                    )
                except _empty_typed_hash_module().EmptyTypedHashProjectionError as error:
                    raise ProjectionError(str(error)) from error
            array_visibility_wrapper = False
            array_plan = self._empty_typed_array_projection_plan
            if (
                self._empty_typed_array_route == "inventory"
                and array_plan is not None
                and len(children) == 1
            ):
                try:
                    array_visibility_wrapper = array_plan.authenticates_visibility_wrapper(
                        self, raw, children[0]
                    )
                except _empty_typed_array_module().EmptyTypedArrayProjectionError as error:
                    raise ProjectionError(str(error)) from error
            certified_visibility_wrapper = hash_visibility_wrapper or array_visibility_wrapper
            if (context not in {"nominal", "nominal-root"} or len(children) != 1) and not certified_visibility_wrapper:
                raise ProjectionError("visibility wrapper outside supported nominal declaration")
            if (self.uses_full_ast_fields and
                    (set(raw) != {"ref", "kind", "span", "visibility", "path_is_absolute", "is_struct", "is_abstract", "children"} or
                     not all(raw.get(flag) is False for flag in ("path_is_absolute", "is_struct", "is_abstract")))):
                raise ProjectionError("VisibilityModifier carries unrelated metadata in the call-block full-AST schema")
            wrapped_kind = self._child_kind(children[0])
            if certified_visibility_wrapper and wrapped_kind not in {"ClassDef", "MethodDef"}:
                raise ProjectionError("literal inventory visibility wrapper must own its authenticated class or method")
            if (
                self.visibility_multiline_signature_schema == _VISIBILITY_MULTILINE_SIGNATURE_SCHEMA
                and wrapped_kind == "MethodDef"
                and not certified_visibility_wrapper
            ):
                _validate_visibility_multiline_signature_owner(
                    self,
                    raw,
                    context,
                    self._visibility_multiline_signature_plan,
                )
            if wrapped_kind == "ModuleDef" and self.tuple_literal_schema == "tuple-full-ast-v1":
                return _project_tuple_constant_module_visibility(self, raw, context)
            if wrapped_kind == "Assign":
                if context != "nominal" or self.nominal_constant_schema != "nominal-constant-v1":
                    raise ProjectionError(
                        "visibility-wrapped Assign requires the explicit direct nominal constant owner schema"
                    )
                return _project_visible_constant_assignment(self, raw, context)
            if (
                self.property_schema == "property-nominal-v1"
                and wrapped_kind == "Call"
                and (children[0].get("name") == "property" or children[0].get("call_form") == "NominalProperty")
            ):
                return _project_visible_property(self, raw, context)
            if wrapped_kind == "MethodDef":
                wrapped_method_children = self._children(children[0])
                if hash_visibility_wrapper:
                    target_context = "empty-typed-hash-visibility-method"
                elif array_visibility_wrapper:
                    target_context = "empty-typed-array-visibility-method"
                elif wrapped_method_children and self._child_kind(wrapped_method_children[0]) == "MethodSelfReceiver":
                    if self.visibility_receiver_method_schema == "visibility-receiver-method-v1":
                        return _project_visible_receiver_method(self, raw, context)
                    if self.visibility_receiver_class_variable_schema == "visibility-receiver-class-variable-v1":
                        return _project_visible_receiver_class_variable(self, raw, context)
                    raise ProjectionError("visibility-wrapped receiver MethodDef is outside this exact SourceSpan grammar")
                if wrapped_method_children and self._has_direct_class_variable_op_assignment(wrapped_method_children[-1]):
                    raise ProjectionError("visibility-wrapped ClassVariable OpAssign is outside the admitted method-owner corridor")
            elif wrapped_kind == "ClassDef" and self.uses_full_ast_fields:
                pass
            else:
                raise ProjectionError("visibility wrapper only admits a method or call-block-profile ClassDef")
            visibility = raw.get("visibility")
            if visibility not in {"Private", "Protected"}:
                raise ProjectionError("unsupported nominal visibility value")
            fields = {"modifier": visibility}
            if self.uses_full_ast_fields:
                fields["has_doc"] = False
            target_context = (
                "empty-typed-hash-visibility-method"
                if hash_visibility_wrapper and wrapped_kind == "MethodDef"
                else "empty-typed-array-visibility-method"
                if array_visibility_wrapper and wrapped_kind == "MethodDef"
                else "visibility-multiline-method"
                if (
                    self.visibility_multiline_signature_schema == _VISIBILITY_MULTILINE_SIGNATURE_SCHEMA
                    and wrapped_kind == "MethodDef"
                )
                else "visibility-method" if wrapped_kind == "MethodDef" else "nominal"
            )
            return self._make(
                "Crystal::VisibilityModifier", span, fields,
                children=[("exp", lambda: self.emit(children[0], context=target_context))],
            )
        if kind == "MethodDef":
            hash_plan = self._empty_typed_hash_projection_plan
            empty_hash_method = False
            if self._empty_typed_hash_route is not None and hash_plan is not None:
                expected_context = (
                    "nominal" if self._empty_typed_hash_route == "snapshot"
                    else "empty-typed-hash-visibility-method"
                )
                if context == expected_context:
                    try:
                        empty_hash_method = hash_plan.authenticates_method(self, raw)
                    except _empty_typed_hash_module().EmptyTypedHashProjectionError as error:
                        raise ProjectionError(str(error)) from error
            if self._empty_typed_hash_route is not None and not empty_hash_method:
                raise ProjectionError("MethodDef requires its exact active empty typed-hash owner route")
            array_plan = self._empty_typed_array_projection_plan
            empty_array_method = False
            empty_array_inventory_method = False
            expected_array_method_context = {
                "minimal": "nominal",
                "inventory": "empty-typed-array-visibility-method",
                "consumer": "nominal",
            }.get(self._empty_typed_array_route)
            if array_plan is not None and context == expected_array_method_context:
                try:
                    if self._empty_typed_array_route == "inventory":
                        empty_array_inventory_method = array_plan.authenticates_method(self, raw)
                    else:
                        empty_array_method = array_plan.authenticates_method(self, raw)
                except _empty_typed_array_module().EmptyTypedArrayProjectionError as error:
                    raise ProjectionError(str(error)) from error
            if self._empty_typed_array_route == "minimal" and not empty_array_method:
                raise ProjectionError("MethodDef requires its exact active empty typed-Array owner route")
            if self._empty_typed_array_route == "inventory" and not empty_array_inventory_method:
                raise ProjectionError("MethodDef requires its exact active empty typed-Array inventory route")
            if self._empty_typed_array_route == "consumer" and not empty_array_method:
                raise ProjectionError("MethodDef requires its exact active empty typed-Array consumer route")
            visibility_multiline_method = (
                context == "visibility-multiline-method"
                and self.visibility_multiline_signature_schema == _VISIBILITY_MULTILINE_SIGNATURE_SCHEMA
            )
            if context not in {"nominal", "visibility-method"} and not visibility_multiline_method and not empty_hash_method and not empty_array_method and not empty_array_inventory_method:
                raise ProjectionError("MethodDef is only projected within nominal-body context")
            if visibility_multiline_method:
                plan = self._visibility_multiline_signature_plan
                owners = (
                    [owner for owner in plan.owners if owner.method is raw]
                    if plan is not None and plan.bound_projector is self
                    and self._active_projection_root is plan.root
                    else []
                )
                if len(owners) != 1:
                    raise ProjectionError(
                        "visibility multiline MethodDef requires its exact active nominal owner route"
                    )
                # Re-authenticate the entire route at the point where method
                # permissions are granted. The context string and the earlier
                # wrapper dispatch are not themselves an owner certificate.
                _validate_visibility_multiline_signature_owner(
                    self,
                    owners[0].wrapper,
                    "nominal",
                    plan,
                )
            return self._method(
                raw,
                allow_self_parameters=(context == "nominal" and not empty_hash_method and not empty_array_method),
                allow_nominal_if_else=(
                    context == "nominal"
                    and (not empty_array_method or self._empty_typed_array_route == "consumer")
                ),
                allow_generic_types=(
                    context == "nominal" and not empty_hash_method and not empty_array_method
                    and self.ast_field_schema in {"generic-types-v1", "generic-types-v2"}
                ),
                allow_generic_parameter_types=(
                    True
                    if (visibility_multiline_method or empty_hash_method or empty_array_inventory_method)
                    and self.ast_field_schema == "generic-types-v2"
                    else None
                ),
                allow_generic_result_types=(
                    False if visibility_multiline_method or empty_hash_method or empty_array_inventory_method else None
                ),
                allow_union_composition=(
                    (context == "nominal" or visibility_multiline_method or empty_hash_method or empty_array_inventory_method)
                    and self.union_type_schema == "union-type-v1"
                ),
                allow_union_method_result=(
                    context in {"nominal", "visibility-method"}
                    and self.union_type_schema == "union-type-v1"
                    and self.ast_field_schema == "generic-types-v2"
                ),
                allow_union_empty_nop_point=(
                    False if visibility_multiline_method or empty_hash_method or empty_array_inventory_method else None
                ),
                allow_multiline_typed_header=(context == "nominal" or visibility_multiline_method or empty_hash_method or empty_array_inventory_method),
                allow_case_control=context == "nominal" and not empty_hash_method and not empty_array_method,
                allow_method_ivar_assignment=(
                    context == "nominal" and not empty_hash_method
                    or empty_hash_method and self._empty_typed_hash_route == "inventory"
                    or empty_array_inventory_method
                ),
                allow_generic_ivar_types=(
                    (
                        context == "nominal"
                        and not empty_hash_method
                        and (
                            self.method_ivar_generic_parameter_schema == "method-ivar-generic-parameter-v1"
                            or self.shorthand_block_schema == "receiver-shorthand-block-projection-v1"
                        )
                    )
                    or (
                        (visibility_multiline_method or empty_hash_method or empty_array_inventory_method)
                        and self.method_ivar_generic_parameter_schema == "method-ivar-generic-parameter-v1"
                    )
                ),
                allow_visibility_multiline_empty_nop_point=(
                    self.visibility_multiline_signature_schema == _VISIBILITY_MULTILINE_SIGNATURE_SCHEMA
                    and context in {"nominal", "visibility-multiline-method"}
                ),
                visibility_multiline_context=(
                    context if context in {"nominal", "visibility-multiline-method"} else None
                ),
                empty_typed_hash_method_owner=empty_hash_method,
                empty_typed_array_method_owner=empty_array_method or empty_array_inventory_method,
            )
        if kind == "FunctionDef":
            if context != "function-root":
                raise ProjectionError(
                    "FunctionDef requires the SourceSpan root or the bounded file-scope declaration corridor"
                )
            return self._function(raw)
        if kind in {"UnionType", "GroupedType"}:
            if self.union_type_schema != "union-type-v1":
                raise ProjectionError("UnionType/GroupedType is outside SourceSpan projection without union-type-v1")
            return _project_type_composition(self, raw, context)
        if kind == "MethodSelfReceiver":
            if context != "method-receiver" or children or raw.get("value") != "self" or self.source[span[0] : span[1]] != b"self":
                raise ProjectionError("MethodSelfReceiver is only admitted as an exact self receiver leaf")
            return self._make("Crystal::Var", span, {"has_doc": False, "name": "self"})
        if kind == "SelfType":
            if (context not in {"receiver-result", "method-result", "self-parameter"} or not self._exact_leaf_metadata(raw, kind) or
                    raw.get("value") != "self" or self.source[span[0] : span[1]] != b"self"):
                raise ProjectionError("SelfType is only admitted as an exact method result or direct parameter restriction leaf")
            return self._make("Crystal::Self", span, {}, point=True)
        if kind == "Not":
            if self.unary_not_schema != _UNARY_NOT_SCHEMA:
                raise ProjectionError("Not requires the explicit unary-not-v1 source-span selector")
            if context not in {"expression", "method-statement"}:
                raise ProjectionError("Not is only projected in an existing expression slot")
            if self._unary_not_source_index is None:
                self._unary_not_source_index = _build_unary_not_source_index(self.source)
            module_name = "_adamas_source_span_not_projection"
            module = sys.modules.get(module_name)
            if module is None:
                raise ProjectionError("unary-Not source-span projector was not loaded")
            try:
                operand = module.validate_not(
                    self,
                    raw,
                    self._unary_not_source_index,
                    allow_is_a_predicate=(
                        self._is_a_predicate_route == "is-a"
                        and self.profile == _IS_A_PREDICATE_PROFILE
                    ),
                )
            except module.NotProjectionError as error:
                raise ProjectionError(str(error)) from error
            plan = self._not_call_block_ownership_plan
            operand_context = (
                "method-statement"
                if plan is not None and plan.authenticates_edge(
                    self.source, self._active_projection_root, raw, operand,
                )
                else "expression"
            )
            return self._make(
                "Crystal::Not",
                span,
                {},
                children=[("exp", lambda: self.emit(operand, context=operand_context))],
            )
        if kind == "NilableType":
            raise ProjectionError("NilableType may only be projected from a type slot")
        if kind in {"MethodSignature", "MethodBody", "MethodParameter", "InstanceVariableParameter", "ParameterDefault"}:
            raise ProjectionError(f"{kind} may only be collapsed by its owning MethodDef")
        if kind == "Call":
            call_form = raw.get("call_form")
            name = raw.get("name")
            named_call_projection = None
            if self._named_call_arguments_projection_plan is not None:
                named_call_projection = self._named_call_arguments_projection_plan.call_for(raw)
            if self.unary_not_schema == _UNARY_NOT_SCHEMA and name == "!":
                raise ProjectionError("Call(name='!') cannot impersonate the source-owned Crystal::Not node")
            if call_form == "IndexWrite" or name == "[]=":
                if self.index_write_schema != _INDEX_WRITE_SCHEMA:
                    raise ProjectionError("IndexWrite Call requires the explicit index-write-v1 selector")
                return _project_index_write(self, raw, context)
            if call_form == "ReceiverParenthesizedShorthand":
                if (
                    self.shorthand_block_schema != "receiver-shorthand-block-projection-v1"
                    or self._shorthand_projection_plan is None
                    or not self._shorthand_projection_plan.is_shorthand_owner(raw)
                    or len(children) != 2
                    or self._child_kind(children[1]) != "ShorthandBlock"
                ):
                    raise ProjectionError(
                        "ReceiverParenthesizedShorthand requires its explicit authenticated owner selector"
                    )
                name_span = self._span(raw, "name_span")
                if not isinstance(name, str) or not name:
                    raise ProjectionError("receiver shorthand Call requires its exact source-owned method name")
                return self._make(
                    "Crystal::Call", span,
                    {
                        "name": name,
                        "name_size": len(name) - int(name.endswith(("=", "@"))),
                        "has_obj": True,
                        "visibility": "Public",
                        "global": False,
                        "expansion": False,
                        "args_in_brackets": False,
                        "has_parentheses": True,
                        "has_named_args": False,
                        "has_block": True,
                        "has_block_arg": False,
                        "has_doc": False,
                    },
                    name_span=name_span,
                    children=[
                        ("obj", lambda: self.emit(children[0], context="expression")),
                        ("block", lambda: self.emit(children[1], context="expression")),
                    ],
                )
            if (call_form in {"IndexRead", "IndexReadSafe"} and (
                    self.index_read_schema == "index-read-v1"
                    or (self.return_while_mode is not None and
                        self.return_while_mode ==
                        _return_while_projection_module().RETURN_WHILE_INDEX_READ_SELECTOR))):
                return _project_index_read(self, raw, context)
            if (
                call_form == "NominalProperty"
                or context in {"nominal-owner-property", "nominal-owner-property-visibility"}
            ):
                return _project_property(self, raw, context)
            if not isinstance(name, str) or call_form not in {
                "Operator", "Implicit", "ParenthesizedDirect", "ImplicitArguments", "Receiver", "ReceiverParenthesized"
            }:
                raise ProjectionError("Call has unsupported name or call form")
            if name == "//" and self.floor_division_schema != _FLOOR_DIVISION_SCHEMA:
                raise ProjectionError("Call(name='//') requires the explicit floor-division-v1 selector")
            if (
                name == "//"
                and self.shorthand_block_schema == "receiver-shorthand-block-projection-v1"
                and (
                    self._shorthand_projection_plan is None
                    or not self._shorthand_projection_plan.is_floor_division_ancestor(raw)
                )
            ):
                raise ProjectionError("floor division in the shorthand profile must be an authenticated corridor ancestor")
            if name == "//" and call_form != "Operator":
                raise ProjectionError("floor-division-v1 requires the source-owned Operator Call form")
            has_receiver = call_form in {"Operator", "Receiver", "ReceiverParenthesized"}
            if has_receiver and not children:
                raise ProjectionError("receiver Call is missing its receiver")
            receiver = children[0] if has_receiver else None
            arguments = children[1:] if has_receiver else children
            named_arguments = ()
            if named_call_projection is not None:
                if (
                    call_form != named_call_projection.call_form
                    or name != named_call_projection.name
                    or span != named_call_projection.call_span
                    or receiver is not named_call_projection.receiver_ref
                ):
                    raise ProjectionError("named-call plan differs from its source-owned Call")
                receiver = named_call_projection.receiver_ref
                arguments = list(named_call_projection.positional_refs)
                named_arguments = named_call_projection.named_arguments
            getter_owner = context == "nominal-owner-getter"
            getter_declaration_children = (
                self._children(arguments[0])
                if getter_owner and len(arguments) == 1 and self._child_kind(arguments[0]) == "TypeDeclaration"
                else []
            )
            if getter_owner and (
                self.ast_field_schema != "generic-types-v2" or name != "getter" or
                call_form != "ImplicitArguments" or receiver is not None or len(arguments) != 1 or
                self._child_kind(arguments[0]) != "TypeDeclaration" or len(getter_declaration_children) != 2 or
                self._child_kind(getter_declaration_children[0]) != "Var"
            ):
                raise ProjectionError("generic getter type requires one direct receiver-free getter declaration with a local target")
            if call_form == "Operator":
                if receiver is None:
                    raise ProjectionError("Operator Call is missing its receiver")
                if not arguments and name in {"+", "-"}:
                    if any(key in raw for key in ("value", "integer_literal", "end_span", "visibility")):
                        raise ProjectionError("unary Operator Call cannot carry payload or declaration metadata")
                    if raw.get("name_span") is not None:
                        raise ProjectionError("unary Operator Call must leave name_span absent for the candidate schema")
                    name_span = self._unary_operator_name_span(name, span, self._span(receiver))
                else:
                    if len(arguments) != 1:
                        raise ProjectionError("binary operator Call must have exactly one right operand")
                    if name == "//":
                        module = _floor_division_projection_module()
                        try:
                            name_span = module.project_name_span(self.source, raw)
                        except module.FloorDivisionProjectionError as error:
                            raise ProjectionError(str(error)) from error
                    else:
                        name_span = self._operator_name_span(
                            name, span, self._span(receiver), self._span(arguments[0])
                        )
                    if name in {"+", "-"}:
                        try:
                            event = _pin_location_compat_module().leading_decimal_replay(
                                self.source,
                                name_span[1],
                                arguments[0],
                                self._span,
                                self._child_kind,
                            )
                        except ValueError as error:
                            raise ProjectionError(str(error)) from error
                        if event is not None:
                            self._pin_location_replay_events.append(event)
                if raw.get("name_span") is not None and self._span(raw, "name_span") != name_span:
                    raise ProjectionError("Operator Call name_span disagrees with its source-owned operator token")
            else:
                name_span = self._span(raw, "name_span")
            edges: list[tuple[str, Callable[[], Projected]]] = []
            if receiver is not None:
                plan = self._not_call_block_ownership_plan
                receiver_context = (
                    "method-statement"
                    if plan is not None and plan.authenticates_edge(
                        self.source, self._active_projection_root, raw, receiver,
                    )
                    else "expression"
                )
                edges.append(("obj", lambda: self.emit(receiver, context=receiver_context)))
            edges.extend(
                (
                    f"args[{index}]",
                    lambda arg=arg, index=index: self.emit(
                        arg,
                        context="nominal-owner-getter-declaration"
                        if getter_owner and index == 0 else "expression",
                    ),
                )
                for index, arg in enumerate(arguments)
            )
            edges.extend(
                (
                    f"named_args[{index}]",
                    lambda item=item: self.emit(item.ref, context="expression"),
                )
                for index, item in enumerate(named_arguments)
            )
            fields = {
                "name": name, "has_obj": has_receiver, "visibility": "Public", "global": False,
                "expansion": False, "args_in_brackets": False,
                "has_parentheses": call_form in {"ParenthesizedDirect", "ReceiverParenthesized"},
                "has_named_args": bool(named_arguments), "has_block": False, "has_block_arg": False, "has_doc": False,
            }
            if self.uses_full_ast_fields and (
                self.union_type_schema != "union-type-v1"
                or (
                    self._is_a_predicate_route == "ternary-expression"
                    and self.profile == _TERNARY_EXPRESSION_PROFILE
                )
                or (
                    self._is_a_predicate_route == "is-a"
                    and self.profile == _IS_A_PREDICATE_PROFILE
                )
            ):
                fields["name_size"] = len(name) - int(name.endswith(("=", "@")))
            output_span = span
            if (
                self.shorthand_block_schema == "receiver-shorthand-block-projection-v1"
                and self._shorthand_projection_plan is not None
                and self._shorthand_projection_plan.is_body_spine(raw)
            ):
                output_span = self._shorthand_projection_plan.projected_body_span(raw)
            return self._make(
                "Crystal::Call", output_span,
                fields,
                name_span=name_span,
                children=edges,
            )
        if kind == "NamedArgument":
            plan = self._named_call_arguments_projection_plan
            projection = None if plan is None else plan.named_for(raw)
            if projection is None:
                raise ProjectionError("NamedArgument is outside the complete-root source-owned projection plan")
            name = raw.get("name")
            name_span = self._span(raw, "name_span")
            children = self._children(raw)
            if (
                name != projection.name
                or name_span != projection.key_span
                or span != projection.full_span
                or len(children) != 1
                or children[0] is not projection.value_ref
                or self._span(children[0]) != projection.value_span
            ):
                raise ProjectionError("NamedArgument differs from its exact source-owned key/value occurrence")
            return self._make(
                "Crystal::NamedArgument",
                span,
                {"name": projection.name},
                children=[("value", lambda: self.emit(children[0], context="expression"))],
            )
        if kind == "CallWithBlock":
            mapped_receiver_brace_fact = None
            if self._receiver_brace_control_projection_plan is not None:
                helper = _receiver_brace_control_module()
                mapped_receiver_brace_fact = helper.fact_for_wrapper(
                    self._receiver_brace_control_projection_plan, raw,
                )
            if mapped_receiver_brace_fact is not receiver_brace_fact:
                raise ProjectionError("CallWithBlock receiver-brace fact is outside its exact condition parent")
            if receiver_brace_fact is not None and postfix_parent is None:
                raise ProjectionError(
                    "source-authenticated receiver-brace CallWithBlock must remain the direct postfix condition"
                )
            if self.implicit_method_call_block_schema == "source-span-method-implicit-call-block-v1":
                helper = _implicit_method_call_block_projection_module()
                try:
                    return helper.project_implicit_method_call_block(
                        self,
                        raw,
                        context,
                        self._implicit_method_call_block_projection_plan,
                    )
                except helper.ImplicitMethodCallBlockProjectionError as error:
                    raise ProjectionError(str(error)) from error
            return _project_call_with_block(
                self, raw, context, postfix_parent=postfix_parent,
                receiver_brace_fact=receiver_brace_fact,
            )
        if kind == "NilPredicate":
            is_a_predicate_receiver = (
                self._is_a_predicate_route == "is-a"
                and self.profile == _IS_A_PREDICATE_PROFILE
                and len(children) == 1
                and self._child_kind(children[0]) == "IsAPredicate"
            )
            shorthand_body_spine = (
                self.shorthand_block_schema == "receiver-shorthand-block-projection-v1"
                and self._shorthand_projection_plan is not None
                and self._shorthand_projection_plan.is_body_spine(raw)
            )
            shorthand_implicit_receiver = (
                shorthand_body_spine
                and len(children) == 1
                and self._shorthand_projection_plan.is_implicit_receiver(children[0])
            )
            expected_fields = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
            if (context not in {"expression", "method-statement"} or set(raw) != expected_fields or
                    raw.get("path_is_absolute") is not False or raw.get("is_struct") is not False or
                    raw.get("is_abstract") is not False or len(children) != 1 or
                    (not self._is_and_operand_kind(children[0]) and
                     not shorthand_implicit_receiver and not is_a_predicate_receiver)):
                raise ProjectionError("NilPredicate requires one admitted expression receiver and no unrelated metadata")
            receiver_span = self._span(children[0])
            if not shorthand_body_spine and not self._valid_nil_predicate_layout(receiver_span, span):
                raise ProjectionError("NilPredicate must own its exact receiver, dot/trivia, nil? token, and optional adjacent empty parentheses")
            output_span = (
                self._shorthand_projection_plan.projected_body_span(raw)
                if shorthand_body_spine else span
            )
            return self._make(
                "Crystal::IsA", output_span, {"nil_check": True},
                children=[
                    ("obj", lambda: self.emit(children[0], context="expression")),
                    ("const", self._synthetic_unlocated_global_nil_path),
                ],
            )
        if kind == "NilableCast":
            shorthand_body_spine = (
                self.shorthand_block_schema == "receiver-shorthand-block-projection-v1"
                and self._shorthand_projection_plan is not None
                and self._shorthand_projection_plan.is_body_spine(raw)
            )
            shorthand_implicit_receiver = (
                shorthand_body_spine
                and len(children) == 2
                and self._shorthand_projection_plan.is_implicit_receiver(children[0])
            )
            expected_fields = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
            if (context not in {"expression", "method-statement"} or set(raw) != expected_fields or
                    raw.get("path_is_absolute") is not False or raw.get("is_struct") is not False or
                    raw.get("is_abstract") is not False or len(children) != 2 or
                    (not self._is_and_operand_kind(children[0]) and not shorthand_implicit_receiver) or
                    self._child_kind(children[1]) not in {"Path", "NilableType"}):
                raise ProjectionError("NilableCast requires one admitted expression receiver, one Path/NilableType target, and no unrelated metadata")
            receiver_span = self._span(children[0])
            target_span = self._span(children[1])
            if not shorthand_body_spine and not self._valid_nilable_cast_layout(receiver_span, target_span, span):
                raise ProjectionError("NilableCast must own its exact receiver, dot/trivia, as? token, target, and closing parenthesis")
            output_span = (
                self._shorthand_projection_plan.projected_body_span(raw)
                if shorthand_body_spine else span
            )
            return self._make(
                "Crystal::NilableCast", output_span, {},
                children=[
                    ("obj", lambda: self.emit(children[0], context="expression")),
                    ("to", lambda: self.emit(children[1], context="type")),
                ],
            )
        if kind == "Var":
            name = raw.get("name")
            if children or not isinstance(name, str):
                raise ProjectionError("Var requires a name and no children")
            return self._make("Crystal::Var", span, {"name": name, "has_doc": False})
        if kind == "InstanceVariable":
            name = raw.get("name")
            if children or not isinstance(name, str):
                raise ProjectionError("InstanceVariable requires a name and no children")
            return self._make("Crystal::InstanceVar", span, {"name": name})
        if kind == "ReadInstanceVar":
            name = raw.get("name")
            name_span = self._span(raw, "name_span")
            if (set(raw) != {"ref", "kind", "span", "name", "name_span", "path_is_absolute", "is_struct", "is_abstract", "children"} or
                    not isinstance(name, str) or not self._valid_instance_variable_spelling(name) or
                    self.source[name_span[0] : name_span[1]] != name.encode("utf-8") or len(children) != 1 or
                    not self._is_and_operand_kind(children[0]) or
                    raw.get("path_is_absolute") is not False or raw.get("is_struct") is not False or
                    raw.get("is_abstract") is not False):
                raise ProjectionError("ReadInstanceVar requires one admitted expression receiver, exact @name, and no unrelated metadata")
            receiver_span = self._span(children[0])
            if (span != (receiver_span[0], name_span[1]) or
                    not self._valid_receiver_instance_variable_layout(receiver_span, name_span)):
                raise ProjectionError("ReadInstanceVar must own a nonempty receiver, exact same-line dot corridor, and complete span")
            return self._make(
                "Crystal::ReadInstanceVar", span, {"name": name},
                children=[("obj", lambda: self.emit(children[0], context="expression"))],
            )
        if kind == "ClassVariable":
            name = raw.get("name")
            spelling = self.source[span[0] : span[1]].decode("utf-8")
            if (children or not isinstance(name, str) or not name.startswith("@@") or len(name) <= 2 or
                    spelling != name or raw.get("value") is not None or raw.get("integer_literal") is not None or
                    raw.get("call_form") is not None or raw.get("name_span") is not None or raw.get("end_span") is not None or
                    raw.get("path_is_absolute") or raw.get("is_struct") or raw.get("is_abstract") or raw.get("visibility") is not None):
                raise ProjectionError("ClassVariable requires one exact source-owned @@name spelling, no children, and no payload/metadata")
            return self._make("Crystal::ClassVar", span, {"name": name})
        if kind == "Assign":
            if len(children) != 2:
                raise ProjectionError("Assign requires target and value")
            if (
                self.assignment_rhs_if_schema == "assignment-rhs-if-v1"
                and self._active_projection_root is not None
                and self._assignment_rhs_if_projection_plan is not None
            ):
                assignment_module = _assignment_rhs_if_projection_module()
                assignment_rhs_if_fact = assignment_module.assignment_fact(
                    self._assignment_rhs_if_projection_plan, raw,
                )
                if assignment_rhs_if_fact is not None and (
                    span != (
                        assignment_rhs_if_fact.assignment_start_byte,
                        assignment_rhs_if_fact.assignment_end_byte,
                    )
                    or self._span(children[0]) != (
                        assignment_rhs_if_fact.target_start_byte,
                        assignment_rhs_if_fact.target_end_byte,
                    )
                    or self._span(children[1]) != (
                        assignment_rhs_if_fact.rhs_if_start_byte,
                        assignment_rhs_if_fact.rhs_if_end_byte,
                    )
                ):
                    raise ProjectionError(
                        "assignment-RHS If Assign emission differs from its exact source-authenticated fact"
                    )
            if context == "empty-typed-array-method-statement":
                plan = self._empty_typed_array_projection_plan
                if self._empty_typed_array_route != "inventory" or plan is None:
                    raise ProjectionError("empty typed-Array Assign has no active inventory owner plan")
                try:
                    authenticated = (
                        plan.authenticates_assignment(self, raw)
                        and plan.authorizes_instance_variable_assignment(self, raw)
                    )
                except _empty_typed_array_module().EmptyTypedArrayProjectionError as error:
                    raise ProjectionError(str(error)) from error
                value_kind = self._child_kind(children[1])
                if (
                    not authenticated
                    or self._child_kind(children[0]) != "InstanceVariable"
                    or value_kind not in {"ArrayLiteral", "HashLiteral"}
                ):
                    raise ProjectionError("Assign is outside the exact empty typed-Array inventory literal edge")
                if value_kind == "HashLiteral":
                    value_context = "empty-typed-array-hash-value"
                    value_options = {"empty_hash_assignment": raw}
                else:
                    value_context = "empty-typed-array-assignment-value"
                    value_options = {}
                return self._make(
                    "Crystal::Assign", span, {"has_doc": False},
                    children=[
                        ("target", lambda: self.emit(children[0], context="expression")),
                        (
                            "value",
                            lambda: self.emit(
                                children[1],
                                context=value_context,
                                **value_options,
                            ),
                        ),
                    ],
                )
            if context == "empty-typed-hash-method-statement":
                plan = self._empty_typed_hash_projection_plan
                if self._empty_typed_hash_route is None or plan is None:
                    raise ProjectionError("empty typed-hash Assign has no active complete-root owner plan")
                try:
                    authenticated = plan.authenticates_assignment(self, raw)
                    if self._empty_typed_hash_route == "inventory":
                        authenticated = (
                            authenticated
                            and plan.authorizes_instance_variable_assignment(self, raw)
                        )
                except _empty_typed_hash_module().EmptyTypedHashProjectionError as error:
                    raise ProjectionError(str(error)) from error
                expected_target = "Var" if self._empty_typed_hash_route == "snapshot" else "InstanceVariable"
                if (
                    not authenticated
                    or self._child_kind(children[0]) != expected_target
                    or self._child_kind(children[1]) != "HashLiteral"
                ):
                    raise ProjectionError("Assign is outside the exact empty typed-hash owner edge")
                return self._make(
                    "Crystal::Assign", span, {"has_doc": False},
                    children=[
                        ("target", lambda: self.emit(children[0], context="expression")),
                        (
                            "value",
                            lambda: self.emit(
                                children[1],
                                context="empty-typed-hash-value",
                                empty_hash_assignment=raw,
                            ),
                        ),
                    ],
                )
            if context in {
                "visibility-classvar-method-statement",
                "visibility-classvar-block-statement",
            } and (
                self._child_kind(children[0]) != "Var"
                or self._child_kind(children[1]) != "OpAssign"
            ):
                raise ProjectionError(
                    "visible ClassVariable local RHS requires exactly one Var = ClassVariable OpAssign layer"
                )
            if context == "method-ivar-block-statement":
                if (self.method_ivar_assignment_schema != "method-ivar-assignment-v1" or
                        self._child_kind(children[0]) != "InstanceVariable" or
                        self._child_kind(children[1]) != "NumberLiteral"):
                    raise ProjectionError(
                        "method-ivar block statement requires the explicit InstanceVariable/NumberLiteral assignment selector"
                    )
            if self._child_kind(children[0]) == "Path":
                if (
                    self.nominal_constant_schema == "nominal-constant-v1"
                    and context in {
                        "nominal-owner-constant",
                        "nominal-owner-constant-visibility",
                    }
                ):
                    return _project_constant_assignment(self, raw, context)
                raise ProjectionError(
                    "Path-target Assign requires the explicit direct nominal constant owner schema"
                )
            if self._child_kind(children[0]) == "ClassVariable" and context != "nominal":
                raise ProjectionError("ClassVariable Assign is only admitted as a direct nominal-body member")
            statement_context = context in {
                "method-statement", "method-block-statement",
                "visibility-classvar-method-statement", "visibility-classvar-block-statement",
            }
            value_kind = self._child_kind(children[1])
            if statement_context and value_kind == "OpAssign":
                value_context = (
                    "visibility-classvar-method-local-assign-value"
                    if context == "visibility-classvar-method-statement" else
                    "visibility-classvar-block-local-assign-value"
                    if context == "visibility-classvar-block-statement" else
                    "method-local-assign-value"
                )
            elif statement_context and value_kind == "CallWithBlock":
                value_context = "method-block-assign-value"
            else:
                value_context = "expression"
            if value_context in {
                "method-local-assign-value", "visibility-classvar-method-local-assign-value",
                "visibility-classvar-block-local-assign-value",
            } and self._child_kind(children[0]) != "Var":
                raise ProjectionError("method-local OpAssign value requires an ordinary Var assignment target")
            if value_context in {
                "method-block-assign-value",
            } and self._child_kind(children[0]) != "Var":
                raise ProjectionError("method CallWithBlock value requires an ordinary Var assignment target")
            return self._make(
                "Crystal::Assign", span, {"has_doc": False},
                children=[
                    ("target", lambda: self.emit(children[0], context="expression")),
                    ("value", lambda: self.emit(children[1], context=value_context)),
                ],
            )
        if kind == "OpAssign":
            if children and self._child_kind(children[0]) == "Var":
                module = _local_op_assign_projection_module()
                selected_block_fact = None
                if context == "method-block-statement":
                    plan = self._implicit_method_call_block_projection_plan
                    if plan is not None:
                        selected_block_fact = plan.fact_for_local_op_assign(
                            self.source,
                            self._active_projection_root,
                            raw,
                        )
                try:
                    return module.project_local_op_assign(
                        self,
                        raw,
                        children,
                        span,
                        context=context,
                        selected_block_fact=selected_block_fact,
                    )
                except module.LocalOpAssignProjectionError as error:
                    raise ProjectionError(str(error)) from error
            if len(children) != 2 or self._child_kind(children[0]) != "ClassVariable":
                raise ProjectionError("OpAssign requires exactly one ClassVariable target and one value")
            if context not in {
                "nominal", "method-statement", "method-local-assign-value",
                "visibility-classvar-method-statement", "visibility-classvar-method-local-assign-value",
                "visibility-classvar-block-statement", "visibility-classvar-block-local-assign-value",
            }:
                raise ProjectionError("ClassVariable OpAssign is outside an admitted direct statement slot")
            if (raw.get("value") is not None or raw.get("integer_literal") is not None or
                    raw.get("call_form") is not None or raw.get("path_is_absolute") or raw.get("is_struct") or
                    raw.get("is_abstract") or raw.get("visibility") is not None or raw.get("end_span") is not None):
                raise ProjectionError("ClassVariable OpAssign carries unrelated payload or metadata")
            operator = raw.get("name")
            if operator not in {"+", "-", "*"}:
                raise ProjectionError("ClassVariable OpAssign has an unsupported operator")
            if context.startswith("visibility-classvar-") and (
                operator != "+" or self._child_kind(children[1]) != "NumberLiteral"
            ):
                raise ProjectionError(
                    "visible ClassVariable OpAssign requires the measured += NumberLiteral form"
                )
            name_span = self._span(raw, "name_span")
            target_span = self._span(children[0])
            value_span = self._span(children[1])
            if self._child_kind(children[1]) == "Nop" or value_span[0] >= value_span[1]:
                raise ProjectionError("ClassVariable OpAssign requires a nonempty value")
            if span != (target_span[0], value_span[1]):
                raise ProjectionError("ClassVariable OpAssign span must run from target start through value end")
            if (name_span[0] < target_span[1] or name_span[1] > value_span[0] or
                    self._skip_syntax_trivia(target_span[1], name_span[0]) != name_span[0] or
                    self._skip_syntax_trivia(name_span[1], value_span[0]) != value_span[0]):
                raise ProjectionError("ClassVariable OpAssign operator is outside its target/value gap")
            if self.source[name_span[0] : name_span[1]] != (operator + "=").encode("ascii"):
                raise ProjectionError("ClassVariable OpAssign operator anchor does not own its exact token")
            return self._make(
                "Crystal::OpAssign", span, {"op": operator},
                name_span=name_span,
                children=[
                    ("target", lambda: self.emit(children[0], context="expression")),
                    ("value", lambda: self.emit(children[1], context="expression")),
                ],
            )
        if kind == "While":
            function_control_flow_while = False
            function_plan = self._function_control_flow_projection_plan
            if (
                self.function_control_flow_schema is not None
                and function_plan is not None
                and raw is function_plan.while_node
            ):
                function_module = _function_control_flow_projection_module()
                function_control_flow_while = function_plan.owns_while(
                    self.source,
                    self._active_projection_root,
                    raw,
                    children,
                    span,
                )
                if not function_control_flow_while:
                    raise ProjectionError(
                        "FunctionDef While no longer matches its complete-root source plan"
                    )
            module = _while_projection_module()
            try:
                return module.project_while(
                    self,
                    raw,
                    children,
                    span,
                    context=context,
                    while_statement_scope=while_statement_scope or function_control_flow_while,
                    break_next_projection_plan=self._break_next_projection_plan,
                    return_while_projection_plan=self._return_while_projection_plan,
                )
            except module.WhileProjectionError as error:
                raise ProjectionError(str(error)) from error
        if kind in {"If", "Unless"}:
            if len(children) != 3:
                raise ProjectionError(f"{kind} requires condition, then, and absent-else slots")
            return_while_control_fact = None
            return_while_chain_fact = None
            if (
                self.return_while_mode is not None
                and self._return_while_projection_plan is not None
                and self._active_projection_root is not None
            ):
                try:
                    if not self._return_while_projection_plan.matches(
                        self.source,
                        self._active_projection_root,
                    ):
                        raise ProjectionError(
                            "ReturnWhile conditional grant differs from the active complete source root"
                        )
                    return_while_control_fact = self._return_while_projection_plan.control_fact(raw)
                    if kind == "If":
                        return_while_chain_fact = self._return_while_projection_plan.chain_fact(raw)
                except _return_while_projection_module().ReturnWhileProjectionError as error:
                    raise ProjectionError(str(error)) from error
                for fact in (return_while_control_fact, return_while_chain_fact):
                    if fact is not None and (
                        fact.kind != kind
                        or span != (fact.start_byte, fact.end_byte)
                    ):
                        raise ProjectionError(
                            "ReturnWhile conditional no longer matches its exact source-bound fact"
                        )
                if (
                    return_while_control_fact is not None
                    and return_while_control_fact.chain_member
                    != (return_while_chain_fact is not None)
                ):
                    raise ProjectionError(
                        "ReturnWhile control and sealed If-chain membership facts disagree"
                    )
            elsif_chain_fact = None
            if (
                kind == "If"
                and self.elsif_chain_schema == "if-elsif-chain-v1"
                and self._active_projection_root is not None
            ):
                chain_module = _elsif_chain_projection_module()
                elsif_chain_fact = chain_module.member_fact(self._elsif_chain_projection_plan, raw)
            assignment_rhs_if_fact = None
            if (
                kind == "If"
                and self.assignment_rhs_if_schema == "assignment-rhs-if-v1"
                and self._active_projection_root is not None
                and self._assignment_rhs_if_projection_plan is not None
            ):
                assignment_module = _assignment_rhs_if_projection_module()
                assignment_rhs_if_fact = assignment_module.control_fact(
                    self._assignment_rhs_if_projection_plan, raw,
                )
                if assignment_rhs_if_fact is not None and (
                    span != (assignment_rhs_if_fact.start_byte, assignment_rhs_if_fact.end_byte)
                    or self._span(children[0]) != (
                        assignment_rhs_if_fact.condition_start_byte,
                        assignment_rhs_if_fact.condition_end_byte,
                    )
                    or self._span(children[1]) != (
                        assignment_rhs_if_fact.then_start_byte,
                        assignment_rhs_if_fact.then_end_byte,
                    )
                    or self._span(children[2]) != (
                        assignment_rhs_if_fact.else_value_start_byte,
                        assignment_rhs_if_fact.else_value_end_byte,
                    )
                    or self._span(raw, "end_span") != (
                        assignment_rhs_if_fact.end_start_byte,
                        assignment_rhs_if_fact.end_end_byte,
                    )
                    or self.source[
                        assignment_rhs_if_fact.else_start_byte:
                        assignment_rhs_if_fact.else_end_byte
                    ] != b"else"
                ):
                    raise ProjectionError(
                        "assignment-RHS If control emission differs from its exact source-authenticated fact"
                    )
            function_control_flow_else_byte: int | None = None
            function_plan = self._function_control_flow_projection_plan
            if (
                kind == "If"
                and self.function_control_flow_schema is not None
                and function_plan is not None
                and raw is function_plan.if_node
            ):
                function_control_flow_module = _function_control_flow_projection_module()
                function_control_flow_else_byte = function_plan.authored_else_byte(
                    self.source,
                    self._active_projection_root,
                    raw,
                    children,
                    span,
                )
                if function_control_flow_else_byte is None:
                    raise ProjectionError(
                        "FunctionDef If no longer matches its complete-root source plan"
                    )
            authored_else = (
                function_control_flow_else_byte is not None
                or (
                    self._child_kind(children[2]) != "Nop"
                    if elsif_chain_fact is None
                    else (elsif_chain_fact.linked_node_index is not None or elsif_chain_fact.explicit_else)
                )
                or (
                    return_while_chain_fact is not None
                    and (
                        return_while_chain_fact.linked_node_index is not None
                        or return_while_chain_fact.explicit_else
                    )
                )
                or (
                    return_while_control_fact is not None
                    and return_while_control_fact.else_byte is not None
                )
            )
            return_while_path = (
                return_while_control_fact is not None or return_while_chain_fact is not None
            )
            nominal_if_else_path = (
                authored_else
                and kind == "If"
                and self.nominal_if_else_schema == _NOMINAL_IF_ELSE_SCHEMA
                and context == "method-statement"
                and nominal_if_else_statement
            )
            nominal_unless_else_path = (
                authored_else
                and kind == "Unless"
                and self._empty_typed_array_route == "consumer"
                and self._empty_typed_array_projection_plan is not None
                and self.nominal_unless_else_schema == "nominal-unless-else-v1"
                and context == "method-statement"
                and nominal_if_else_statement
            )
            assignment_rhs_if_path = (
                authored_else
                and kind == "If"
                and self.assignment_rhs_if_schema == "assignment-rhs-if-v1"
                and assignment_rhs_if_fact is not None
            )
            function_control_flow_path = (
                authored_else
                and kind == "If"
                and self.function_control_flow_schema == "source-span-function-if-while-v1"
                and function_control_flow_else_byte is not None
            )
            case_control_selected = self.case_control_schema == "case-when-control-full-ast-v1"
            case_control_path = (
                case_control_selected
                and case_control_scope
                and context == "method-statement"
                and _case_control_has_case_on_then_path(raw)
            )
            condition_context = "expression"
            condition_parent = None
            receiver_brace_fact = None
            if self._receiver_brace_control_projection_plan is not None:
                helper = _receiver_brace_control_module()
                receiver_brace_fact = helper.fact_for_control(
                    self._receiver_brace_control_projection_plan, raw,
                )
            is_a_predicate_condition = (
                self._is_a_predicate_route == "is-a"
                and self.profile == _IS_A_PREDICATE_PROFILE
                and context == "method-statement"
                and self._child_kind(children[0]) == "IsAPredicate"
            )
            is_a_if_else_path = (
                authored_else
                and kind == "If"
                and is_a_predicate_condition
                and nominal_if_else_statement
            )
            is_a_unless_else_path = (
                authored_else
                and kind == "Unless"
                and is_a_predicate_condition
                and nominal_if_else_statement
            )
            if authored_else and elsif_chain_fact is None and not (
                nominal_if_else_path
                or nominal_unless_else_path
                or is_a_if_else_path
                or is_a_unless_else_path
                or assignment_rhs_if_path
                or function_control_flow_path
                or return_while_path
            ):
                raise ProjectionError(f"{kind} explicit else branch is outside this nominal-method projection")
            if not authored_else:
                self._claim_ref(children[2])
            if (
                self.block_parameter_schema
                and context in {"method-statement", "method-block-statement"}
                and self._child_kind(children[0]) == "CallWithBlock"
            ):
                condition_context = "method-call-block-condition"
                condition_parent = raw
            if receiver_brace_fact is not None:
                if (condition_parent is not raw or self._child_kind(children[0]) != "CallWithBlock" or
                        receiver_brace_fact.keyword.lower() != kind.lower()):
                    raise ProjectionError(
                        "source-authenticated receiver-brace condition is outside its exact direct postfix slot"
                    )
            if return_while_chain_fact is not None:
                if (
                    return_while_chain_fact.linked_node_index is not None
                    or return_while_chain_fact.explicit_else
                ):
                    else_child = lambda: self.emit(
                        children[2],
                        context="expression",
                        while_statement_scope=while_statement_scope,
                    )
                else:
                    else_child = self._nop
            elif return_while_control_fact is not None:
                if return_while_control_fact.else_byte is not None:
                    else_child = lambda: self.emit(
                        children[2],
                        context="expression",
                        while_statement_scope=while_statement_scope,
                    )
                else:
                    else_child = self._nop
            elif elsif_chain_fact is not None:
                if elsif_chain_fact.linked_node_index is not None or elsif_chain_fact.explicit_else:
                    else_child = lambda: self.emit(
                        children[2],
                        context="expression",
                        while_statement_scope=while_statement_scope,
                    )
                else:
                    else_child = self._nop
            elif (
                nominal_if_else_path
                or nominal_unless_else_path
                or is_a_if_else_path
                or is_a_unless_else_path
                or assignment_rhs_if_path
                or function_control_flow_path
            ):
                else_child = lambda: self.emit(
                    children[2],
                    context="expression",
                    while_statement_scope=while_statement_scope,
                )
            else:
                else_child = self._nop
            if return_while_chain_fact is not None:
                fields = {
                    "else_location": (
                        self.positions.at(return_while_chain_fact.else_location)
                        if return_while_chain_fact.else_location is not None else None
                    ),
                }
                if kind == "If":
                    fields["ternary"] = False
            elif return_while_control_fact is not None:
                else_location = None
                if return_while_control_fact.else_byte is not None:
                    if return_while_control_fact.else_token != "else":
                        raise ProjectionError(
                            "ordinary ReturnWhile If/Unless control has a non-else marker"
                        )
                    if kind == "If":
                        validated_fields, marker = _validate_nominal_if_else(self, raw)
                    else:
                        validated_fields, marker = _validate_nominal_unless_else(self, raw)
                    if marker != return_while_control_fact.else_byte:
                        raise ProjectionError(
                            "ReturnWhile explicit else differs from the existing nominal If/Unless contract"
                        )
                    else_location = validated_fields["else_location"]
                fields = {"else_location": else_location}
                if kind == "If":
                    fields["ternary"] = False
            elif elsif_chain_fact is not None:
                fields = {
                    "ternary": False,
                    "else_location": (
                        self.positions.at(elsif_chain_fact.else_location)
                        if elsif_chain_fact.else_location is not None else None
                    ),
                }
            elif assignment_rhs_if_path:
                fields = {
                    "ternary": False,
                    "else_location": self.positions.at(assignment_rhs_if_fact.else_start_byte),
                }
            elif function_control_flow_path:
                fields = {
                    "ternary": False,
                    "else_location": self.positions.at(function_control_flow_else_byte),
                }
            elif case_control_selected:
                fields, _then_node = _validate_case_control(
                    self,
                    raw,
                    kind,
                    require_case_gaps=case_control_path,
                )
            elif nominal_if_else_path or is_a_if_else_path:
                fields, _else_marker = _validate_nominal_if_else(self, raw)
            elif nominal_unless_else_path or is_a_unless_else_path:
                fields, _else_marker = _validate_nominal_unless_else(self, raw)
            elif self.ast_field_schema == "legacy-v1":
                fields = {"has_else_location": False}
                if kind == "If":
                    fields = {"ternary": False, "has_else_location": False}
            else:
                fields = {"else_location": None}
                if kind == "If":
                    fields = {"ternary": False, "else_location": None}
            return self._make(
                "Crystal::" + kind, span, fields,
                children=[
                    (
                        "cond",
                        lambda: self.emit(
                            children[0],
                            context=condition_context,
                            postfix_parent=condition_parent,
                            receiver_brace_fact=receiver_brace_fact,
                        ),
                    ),
                    (
                        "then",
                        lambda: self.emit(
                            children[1],
                            context="method-statement" if case_control_path else "expression",
                            case_control_scope=case_control_path,
                            while_statement_scope=while_statement_scope,
                        ),
                    ),
                    (
                        "else",
                        else_child,
                    ),
                ],
            )
        if kind == "Or":
            if len(children) != 2:
                raise ProjectionError("Or requires exactly two operands")
            return self._make(
                "Crystal::Or", span, {},
                children=[
                    ("left", lambda: self.emit(children[0], context="expression")),
                    ("right", lambda: self.emit(children[1], context="expression")),
                ],
            )
        if kind == "And":
            is_a_left_operand = (
                len(children) == 2
                and self._is_a_predicate_route == "is-a"
                and self.profile == _IS_A_PREDICATE_PROFILE
                and self._child_kind(children[0]) == "IsAPredicate"
            )
            if (len(children) != 2 or
                    (not is_a_left_operand and not self._is_and_operand_kind(children[0])) or
                    not self._is_and_operand_kind(children[1]) or
                    raw.get("name") is not None or raw.get("value") is not None or
                    raw.get("integer_literal") is not None or raw.get("call_form") is not None or
                    raw.get("name_span") is not None or raw.get("path_is_absolute") is not False or
                    raw.get("is_struct") is not False or raw.get("is_abstract") is not False or
                    raw.get("visibility") is not None or raw.get("end_span") is not None):
                raise ProjectionError("And requires two operands and no unrelated payload or metadata")
            left_span = self._span(children[0])
            right_span = self._span(children[1])
            if (left_span[0] >= left_span[1] or right_span[0] >= right_span[1] or
                    span != (left_span[0], right_span[1]) or
                    not self._valid_and_layout(left_span, right_span)):
                raise ProjectionError("And requires nonempty ordered operands around an exact source-owned && with valid trivia")
            return self._make(
                "Crystal::And", span, {},
                children=[
                    ("left", lambda: self.emit(children[0], context="expression")),
                    ("right", lambda: self.emit(children[1], context="expression")),
                ],
            )
        if kind == "Return":
            if len(children) > 1:
                raise ProjectionError("Return accepts at most one value")
            return self._make(
                "Crystal::Return", span, {},
                children=[("exp", lambda: self.emit(children[0], context="expression"))] if children else [],
            )
        if kind == "CharLiteral":
            if self.raw_char_literal_schema != _RAW_CHAR_LITERAL_SCHEMA:
                raise ProjectionError("CharLiteral requires its explicit raw-char-literal-v1 selector")
            if not self._exact_leaf_metadata(raw, "CharLiteral"):
                raise ProjectionError("CharLiteral requires the exact source-owned leaf metadata shape")
            raw_char_module = _raw_char_literal_module()
            try:
                codepoint = raw_char_module.codepoint_for_raw_source(self.source, span, raw["value"])
            except raw_char_module.RawCharLiteralProjectionError as error:
                raise ProjectionError(str(error)) from error
            return self._make("Crystal::CharLiteral", span, {"value": {"$char": codepoint}})
        if kind == "StringLiteral":
            value = raw.get("value")
            if children or not isinstance(value, str):
                raise ProjectionError("StringLiteral requires decoded value and no children")
            return self._make("Crystal::StringLiteral", span, {"value": value})
        if kind == "HashLiteral":
            if (
                self._empty_typed_array_route == "inventory"
                and context == "empty-typed-array-hash-value"
                and empty_hash_assignment is not None
            ):
                plan = self._empty_typed_array_projection_plan
                if plan is None:
                    raise ProjectionError("inventory HashLiteral has no active complete-root Array plan")
                try:
                    authenticated = plan.authenticates_hash_literal(
                        self, empty_hash_assignment, raw
                    )
                    shape = _empty_typed_hash_module().validate_hash_literal(self.source, raw)
                except _empty_typed_array_module().EmptyTypedArrayProjectionError as error:
                    raise ProjectionError(str(error)) from error
                except _empty_typed_hash_module().EmptyTypedHashProjectionError as error:
                    raise ProjectionError(str(error)) from error
                if not authenticated:
                    raise ProjectionError("HashLiteral is not the exact authenticated Array inventory value")
                return self._make(
                    "Crystal::HashLiteral",
                    (shape.start, shape.end),
                    {"entries_count": 0, "has_name": False, "has_of": True},
                    children=[
                        ("of.key", lambda: self.emit(shape.key, context="type")),
                        ("of.value", lambda: self.emit(shape.value, context="type")),
                    ],
                )
            if (
                self._empty_typed_hash_route is None
                or context != "empty-typed-hash-value"
                or empty_hash_assignment is None
            ):
                raise ProjectionError(
                    "HashLiteral is outside the authenticated empty typed-hash Assign.value slot"
                )
            plan = self._empty_typed_hash_projection_plan
            if plan is None:
                raise ProjectionError("HashLiteral has no active complete-root owner plan")
            try:
                authenticated = plan.authenticates_hash_value(self, empty_hash_assignment, raw)
                shape = _empty_typed_hash_module().validate_hash_literal(self.source, raw)
            except _empty_typed_hash_module().EmptyTypedHashProjectionError as error:
                raise ProjectionError(str(error)) from error
            if not authenticated:
                raise ProjectionError("HashLiteral is not the exact authenticated Assign.value node")
            return self._make(
                "Crystal::HashLiteral",
                (shape.start, shape.end),
                {"entries_count": 0, "has_name": False, "has_of": True},
                children=[
                    ("of.key", lambda: self.emit(shape.key, context="type")),
                    ("of.value", lambda: self.emit(shape.value, context="type")),
                ],
            )
        if kind == "ArrayLiteral":
            expected_array_context = {
                "minimal": "empty-typed-array-method-body",
                "inventory": "empty-typed-array-assignment-value",
                "consumer": "empty-typed-array-consumer-slot",
            }.get(self._empty_typed_array_route)
            if expected_array_context is None or context != expected_array_context:
                raise ProjectionError(
                    "ArrayLiteral is outside its authenticated complete-root empty typed-Array slot"
                )
            plan = self._empty_typed_array_projection_plan
            if plan is None:
                raise ProjectionError("ArrayLiteral has no active complete-root owner plan")
            try:
                authenticated = plan.authenticates_array_literal(
                    self, raw, context=context
                )
                shape = _empty_typed_array_module().validate_array_literal(self.source, raw)
            except _empty_typed_array_module().EmptyTypedArrayProjectionError as error:
                raise ProjectionError(str(error)) from error
            if not authenticated:
                raise ProjectionError("ArrayLiteral is not the exact authenticated complete-root value")
            return self._make(
                "Crystal::ArrayLiteral",
                (shape.start, shape.end),
                {"elements_count": 0, "has_name": False, "has_of": True},
                children=[("of", lambda: self.emit(shape.element_type, context="type"))],
            )
        if kind == "BoolLiteral":
            value = raw.get("value")
            if (not self._exact_leaf_metadata(raw, kind) or value not in {"true", "false"} or
                    self.source[span[0] : span[1]] != value.encode("ascii")):
                raise ProjectionError("BoolLiteral requires an exact source-owned true/false token and no metadata")
            return self._make("Crystal::BoolLiteral", span, {"value": value == "true"})
        if kind == "NilLiteral":
            expected_fields = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
            start, end = span
            preceding = self.source[start - 1] if start > 0 else None
            following = self.source[end] if end < len(self.source) else None
            identifier_bytes = b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"
            token_boundary_ok = (
                (preceding is None or (preceding not in identifier_bytes and preceding < 0x80 and preceding not in b".:@$")) and
                (following is None or (following not in identifier_bytes and following < 0x80 and following not in b"?!"))
            )
            if (context not in {"expression", "method-statement"} or set(raw) != expected_fields or raw.get("path_is_absolute") is not False or
                    raw.get("is_struct") is not False or raw.get("is_abstract") is not False or children or
                    self.source[span[0] : span[1]] != b"nil" or not token_boundary_ok):
                raise ProjectionError("NilLiteral requires an exact source-owned nil token in method expression context and no payload or children")
            return self._make("Crystal::NilLiteral", span, {})
        if kind == "NumberLiteral":
            payload = raw.get("integer_literal")
            if not isinstance(payload, dict) or type(payload.get("value")) is not int:
                raise ProjectionError("NumberLiteral requires a typed integer payload")
            raw_spelling = payload.get("raw_spelling")
            if not isinstance(raw_spelling, str) or self.source[span[0] : span[1]].decode("utf-8") != raw_spelling:
                raise ProjectionError("NumberLiteral raw spelling does not match its owned source span")
            literal_kind = payload.get("kind")
            value = payload["value"]
            if raw_spelling.endswith("_i64") and literal_kind != "Decimal":
                raise ProjectionError("decimal _i64 source spelling requires the frozen Decimal payload kind")
            decimal_u8_candidate = raw_spelling.endswith("_u8") and bool(raw_spelling[:-3]) and all(
                "0" <= character <= "9" or character == "_" for character in raw_spelling[:-3]
            )
            if decimal_u8_candidate and literal_kind != "DecimalUInt8":
                raise ProjectionError("decimal _u8 source spelling requires the DecimalUInt8 payload kind")
            bare_decimal_match = _BARE_DECIMAL_SPELLING.fullmatch(raw_spelling)
            if bare_decimal_match is not None and literal_kind != "Decimal":
                raise ProjectionError("canonical bare decimal source spelling requires the Decimal payload kind")
            if literal_kind == "HexUInt8":
                kind_name = "u8"
                if not 0 <= value <= 255:
                    raise ProjectionError("HexUInt8 value is outside 0..255")
            elif literal_kind == "Decimal" and raw_spelling.endswith("_i64"):
                if len(raw_spelling.encode("utf-8")) > 42:
                    raise ProjectionError("Decimal _i64 spelling exceeds the 42-byte signed Int64 token width")
                if not _decimal_i64_token_boundary(self.source, span[0], span[1]):
                    raise ProjectionError("Decimal _i64 spelling is adjacent to an identifier or suffix byte")
                match = _DECIMAL_I64_SPELLING.fullmatch(raw_spelling)
                if match is None:
                    raise ProjectionError("Decimal _i64 raw spelling is outside the admitted canonical decimal grammar")
                normalized_spelling = f"{match.group(1)}{match.group(2).replace('_', '')}"
                if raw.get("value") != normalized_spelling:
                    raise ProjectionError("Decimal _i64 node value disagrees with its source-owned spelling")
                if int(normalized_spelling, 10) != value:
                    raise ProjectionError("Decimal _i64 payload disagrees with its source-owned spelling")
                if not -(2**63) <= value <= 2**63 - 1:
                    raise ProjectionError("decimal _i64 literal is outside Int64")
                kind_name = "i64"
            elif literal_kind == "Decimal":
                if len(raw_spelling.encode("utf-8")) > 38:
                    raise ProjectionError("bare Decimal spelling exceeds the 38-byte signed Int64 token width")
                if not _bare_decimal_token_boundary(self.source, span[0], span[1]):
                    raise ProjectionError("bare Decimal spelling is adjacent to a numeric, identifier, or suffix continuation")
                match = _BARE_DECIMAL_SPELLING.fullmatch(raw_spelling)
                if match is None:
                    raise ProjectionError("bare Decimal raw spelling is outside the canonical signed decimal grammar")
                normalized_spelling = f"{match.group(1)}{match.group(2).replace('_', '')}"
                if raw.get("value") != normalized_spelling:
                    raise ProjectionError("bare Decimal node value disagrees with its source-owned spelling")
                if int(normalized_spelling, 10) != value:
                    raise ProjectionError("bare Decimal payload disagrees with its source-owned spelling")
                if not -(2**63) <= value <= 2**63 - 1:
                    raise ProjectionError("bare Decimal literal is outside Int64")
                kind_name = "i32" if -(2**31) <= value < 2**31 else "i64"
            elif literal_kind == "DecimalUInt64":
                if re.fullmatch(r"(?:0|[1-9](?:_?[0-9])*)_u64", raw_spelling) is None:
                    raise ProjectionError("DecimalUInt64 raw spelling is outside the admitted decimal _u64 grammar")
                if not 0 <= value <= 2**64 - 1:
                    raise ProjectionError("DecimalUInt64 value is outside 0..UInt64.max")
                normalized = int(raw_spelling[:-4].replace("_", ""))
                if normalized != value or raw.get("value") != str(value):
                    raise ProjectionError("DecimalUInt64 normalized value disagrees with its source spelling")
                kind_name = "u64"
            elif literal_kind == "DecimalUInt8":
                if not _bare_decimal_token_boundary(self.source, span[0], span[1]):
                    raise ProjectionError("DecimalUInt8 spelling is adjacent to a numeric, identifier, or suffix continuation")
                if re.fullmatch(r"(?:0|[1-9](?:_?[0-9])*)_u8", raw_spelling) is None:
                    raise ProjectionError("DecimalUInt8 raw spelling is outside the admitted decimal _u8 grammar")
                if not 0 <= value <= 255:
                    raise ProjectionError("DecimalUInt8 value is outside 0..255")
                normalized = int(raw_spelling[:-3].replace("_", ""))
                if normalized != value or raw.get("value") != str(value):
                    raise ProjectionError("DecimalUInt8 normalized value disagrees with its source spelling")
                kind_name = "u8"
            else:
                raise ProjectionError("unknown integer literal kind")
            projected_value = normalized_spelling if literal_kind == "Decimal" else str(value)
            if self._is_a_predicate_route == "ternary-expression":
                # The composed ternary tuple also enables union parsing, but its
                # frozen Pin captures retain the generic full-AST
                # NumberLiteral `number_kind` field. Keep the union-only
                # profile's separately measured `kind` schema below.
                kind_field = "number_kind"
            else:
                kind_field = (
                    "number_kind"
                    if self.uses_full_ast_fields and (
                        self.union_type_schema != "union-type-v1"
                        or self.visibility_multiline_signature_schema == _VISIBILITY_MULTILINE_SIGNATURE_SCHEMA
                    ) and
                    (
                        self.index_read_schema != "index-read-v1"
                        or self._empty_typed_array_route == "consumer"
                    )
                    else "kind"
                )
            return self._make("Crystal::NumberLiteral", span, {"value": projected_value, kind_field: kind_name})
        raise ProjectionError(f"candidate syntax kind {kind} is outside SourceSpan projection")

    def _nominal_body(self, raw: dict[str, Any]) -> Projected:
        self._claim_ref(raw)
        declarations = self._children(raw)
        if any(self._child_kind(child) == "Require" for child in declarations):
            raise ProjectionError("Require is outside the exact SourceSpan AST projection")
        def declaration_context(child: dict[str, Any]) -> str:
            if self.property_schema == "property-nominal-v1":
                kind = self._child_kind(child)
                if kind == "Call" and (child.get("name") == "property" or child.get("call_form") == "NominalProperty"):
                    return "nominal-owner-property"
            if self.nominal_constant_schema == "nominal-constant-v1" and self._child_kind(child) == "Assign":
                assignment_children = self._children(child)
                if len(assignment_children) == 2 and self._child_kind(assignment_children[0]) == "Path":
                    return "nominal-owner-constant"
            if self.ast_field_schema != "generic-types-v2":
                return "nominal"
            kind = self._child_kind(child)
            if kind == "TypeDeclaration":
                children = self._children(child)
                if len(children) == 2 and self._child_kind(children[0]) == "InstanceVariable":
                    return "nominal-owner-field"
            if kind == "Call":
                children = self._children(child)
                if (child.get("name") == "getter" and child.get("call_form") == "ImplicitArguments" and
                        len(children) == 1 and self._child_kind(children[0]) == "TypeDeclaration"):
                    declaration_children = self._children(children[0])
                    if len(declaration_children) == 2 and self._child_kind(declaration_children[0]) == "Var":
                        return "nominal-owner-getter"
            return "nominal"

        return self._expressions([
            lambda child=child, context=declaration_context(child): self.emit(child, context=context)
            for child in declarations
        ])

    def _source_root_expressions(self, raw: dict[str, Any]) -> Projected:
        """Project the bounded file-scope binding/update/function/nominal corridor."""
        required = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
        if (set(raw) != required or raw.get("path_is_absolute") is not False or
                raw.get("is_struct") is not False or raw.get("is_abstract") is not False):
            raise ProjectionError("top-level Expressions carries unsupported metadata")
        children = self._children(raw)
        if len(children) < 2:
            raise ProjectionError(
                "file-scope Expressions requires a direct local binding and a later nominal declaration"
            )
        if self._is_a_predicate_route == "ternary-expression":
            if len(children) != 2 or [self._child_kind(child) for child in children] != ["Ternary", "FunctionDef"]:
                raise ProjectionError(
                    "ternary-expression-v1 admits only the measured top-level Ternary followed by one free FunctionDef"
                )
            contexts = ["expression", "function-root"]
        elif self.source_root_require_prefix_schema == _SOURCE_ROOT_REQUIRE_PREFIX_SCHEMA:
            prefix_size = 0
            while prefix_size < len(children) and self._child_kind(children[prefix_size]) == "Require":
                prefix_size += 1
            if prefix_size == 0 or prefix_size == len(children):
                raise ProjectionError(
                    "source-root-require-prefix-v1 requires a nonempty leading Require prefix and nominal declarations"
                )
            if any(self._child_kind(child) not in {"ClassDef", "ModuleDef"} for child in children[prefix_size:]):
                raise ProjectionError(
                    "source-root-require-prefix-v1 admits only direct leading Requires followed by nominal declarations"
                )
            contexts = ["source-root-require"] * prefix_size + ["nominal"] * (len(children) - prefix_size)
            property_nominal_sequence = False
            shorthand_nominal_sequence = False
        else:
            contexts = []
            property_nominal_sequence = (
                self.property_schema == "property-nominal-v1"
                and self.def_field_schema == "call-block-full-ast-v1"
                and self.ast_field_schema == "generic-types-v2"
                and len(children) >= 2
                and all(self._child_kind(child) in {"ClassDef", "ModuleDef"} for child in children)
            )
            shorthand_nominal_sequence = (
                self.shorthand_block_schema == "receiver-shorthand-block-projection-v1"
                and len(children) >= 2
                and all(self._child_kind(child) in {"ClassDef", "ModuleDef"} for child in children)
            )
            if property_nominal_sequence or shorthand_nominal_sequence:
                contexts = ["nominal"] * len(children)
            else:
                saw_nominal = False
                saw_declaration = False
                bound_local_names: set[str] = set()
                for child in children:
                    kind = self._child_kind(child)
                    if kind == "Assign" and not saw_declaration:
                        assignment_children = self._children(child)
                        if len(assignment_children) != 2 or self._child_kind(assignment_children[0]) != "Var":
                            raise ProjectionError("file-scope binding must be a simple outer-local Assign")
                        local_op_assign = _local_op_assign_projection_module()
                        try:
                            bound_local_names.add(
                                local_op_assign.validate_source_root_local_binding(
                                    self.source,
                                    child,
                                    assignment_children,
                                    skip_syntax_trivia=self._skip_syntax_trivia,
                                )
                            )
                        except local_op_assign.LocalOpAssignProjectionError as error:
                            raise ProjectionError(str(error)) from error
                        contexts.append("expression")
                    elif kind == "OpAssign" and not saw_declaration:
                        assignment_children = self._children(child)
                        if len(assignment_children) != 2 or self._child_kind(assignment_children[0]) != "Var":
                            raise ProjectionError("file-scope local OpAssign requires one ordinary local target")
                        local_op_assign = _local_op_assign_projection_module()
                        try:
                            target_name = local_op_assign.local_var_name(
                                self.source,
                                assignment_children[0],
                                "file-scope OpAssign target",
                            )
                        except local_op_assign.LocalOpAssignProjectionError as error:
                            raise ProjectionError(str(error)) from error
                        if target_name not in bound_local_names:
                            raise ProjectionError(
                                "file-scope local OpAssign requires an earlier direct simple Var binding"
                            )
                        contexts.append("source-root-local-op-assign")
                    elif kind in {"ClassDef", "ModuleDef"}:
                        saw_declaration = True
                        saw_nominal = True
                        contexts.append("nominal")
                    elif kind == "FunctionDef" and not saw_nominal:
                        saw_declaration = True
                        contexts.append("function-root")
                    else:
                        raise ProjectionError(
                            "file-scope Expressions is outside the binding/update, typed-function, and nominal corridor"
                        )
                if not saw_nominal or "expression" not in contexts:
                    raise ProjectionError(
                        "file-scope Expressions requires a direct local binding and a later nominal declaration"
                    )

        root_span = self._span(raw)
        first_start = self._span(children[0])[0]
        last_end = self._span(children[-1])[1]
        if self._skip_syntax_trivia(0, first_start) != first_start:
            raise ProjectionError("source before top-level Expressions must contain only admitted syntax trivia")
        previous_end: int | None = None
        for child in children:
            child_start, child_end = self._span(child)
            if child_start >= child_end or (previous_end is not None and child_start < previous_end):
                raise ProjectionError("top-level Expressions children must have ordered, nonoverlapping source spans")
            if previous_end is not None and self._skip_syntax_trivia(previous_end, child_start) != child_start:
                raise ProjectionError("top-level Expressions children must be separated only by admitted syntax trivia")
            previous_end = child_end
        if self._skip_syntax_trivia(last_end, len(self.source)) != len(self.source):
            raise ProjectionError("source after top-level Expressions must contain only admitted syntax trivia")
        if root_span != (first_start, last_end):
            raise ProjectionError("top-level Expressions span must cover its first binding through its final declaration")

        self._claim_ref(raw)
        projected = self._expressions([
            lambda child=child, context=context: self.emit(child, context=context)
            for child, context in zip(children, contexts, strict=True)
        ])
        if (projected.start_byte, projected.end_byte) != root_span:
            raise ProjectionError("projected top-level Expressions span disagrees with its source-owned root span")
        return projected

    def project(
        self,
        root: dict[str, Any],
        *,
        return_while_plan: Any | None = None,
    ) -> dict[str, Any]:
        # This owner certificate is per call and per exact raw root. Clear it
        # on entry and in finally so even a failed projection cannot leave a
        # grant available to a later direct emit or different project call.
        self._not_call_block_ownership_plan = None
        self._visibility_multiline_signature_plan = None
        self._empty_typed_hash_projection_plan = None
        self._empty_typed_array_projection_plan = None
        self._direct_self_is_a_owner_plan = None
        self._break_next_projection_plan = None
        self._elsif_chain_projection_plan = None
        self._receiver_brace_control_projection_plan = None
        self._assignment_rhs_if_projection_plan = None
        self._named_call_arguments_projection_plan = None
        self._function_control_flow_projection_plan = None
        self._implicit_method_call_block_projection_plan = None
        self._return_while_projection_plan = None
        self._generic_value_projection_plan = None
        self._method_keyword_separator_markers_projected = 0
        self._active_projection_root = root
        try:
            if self.generic_value_schema == "generic-value-v1":
                module = _generic_value_projection_module()
                try:
                    self._generic_value_projection_plan = module.build_owner_plan(self, root)
                except module.GenericValueProjectionError as error:
                    raise ProjectionError(str(error)) from error
            if self.return_while_mode is None:
                if return_while_plan is not None:
                    raise ProjectionError(
                        "ReturnWhile projection plan requires its exact selected mode"
                    )
            else:
                if return_while_plan is None:
                    raise ProjectionError(
                        f"{self.return_while_mode} requires its exact complete-root projection plan"
                    )
                return_while_module = _return_while_projection_module()
                try:
                    if (
                        getattr(return_while_plan, "mode", None) != self.return_while_mode
                        or not return_while_plan.matches(self.source, root)
                    ):
                        raise ProjectionError(
                            "ReturnWhile projection plan does not match this complete source root"
                        )
                except return_while_module.ReturnWhileProjectionError as error:
                    raise ProjectionError(str(error)) from error
                self._return_while_projection_plan = return_while_plan
            if self.function_control_flow_schema == "source-span-function-if-while-v1":
                function_control_flow_module = _function_control_flow_projection_module()
                try:
                    self._function_control_flow_projection_plan = (
                        function_control_flow_module.build_function_control_flow_plan(
                            self.source,
                            root,
                        )
                    )
                except function_control_flow_module.FunctionControlFlowProjectionError as error:
                    raise ProjectionError(str(error)) from error
            if self.implicit_method_call_block_schema == "source-span-method-implicit-call-block-v1":
                implicit_method_call_block_module = _implicit_method_call_block_projection_module()
                try:
                    self._implicit_method_call_block_projection_plan = (
                        implicit_method_call_block_module.build_implicit_method_call_block_plan(
                            self.source,
                            root,
                        )
                    )
                except implicit_method_call_block_module.ImplicitMethodCallBlockProjectionError as error:
                    raise ProjectionError(str(error)) from error
            named_calls = _named_call_arguments_projection_module()
            try:
                if self.named_call_arguments_schema is None:
                    source_index = named_calls.discover_source_index(self.source)
                    if source_index.occurrences:
                        raise named_calls.NamedCallProjectionError(
                            "NamedCallSelectorRequired",
                            "$selector",
                            "source-owned parenthesized named-call arguments require their explicit selector",
                        )
                else:
                    self._named_call_arguments_projection_plan = named_calls.build_raw_named_call_plan(
                        self.source,
                        root,
                    )
            except named_calls.NamedCallProjectionError as error:
                raise ProjectionError(f"{error.code} at {error.path}: {error.reason}") from error
            if self.assignment_rhs_if_schema == "assignment-rhs-if-v1":
                assignment_module = _assignment_rhs_if_projection_module()
                try:
                    self._assignment_rhs_if_projection_plan = (
                        assignment_module.build_assignment_rhs_if_projection_plan(self.source, root)
                    )
                except assignment_module.AssignmentRhsIfProjectionError as error:
                    raise ProjectionError(str(error)) from error
            receiver_brace_module = _receiver_brace_control_module()
            try:
                receiver_brace_facts = receiver_brace_module.discover_source_facts(self.source)
            except receiver_brace_module.ReceiverBraceControlError as error:
                raise ProjectionError(str(error)) from error
            if receiver_brace_facts:
                _require_receiver_brace_control_selector(
                    profile=self.profile,
                    def_field_schema=self.def_field_schema,
                    ast_field_schema=self.ast_field_schema,
                    block_parameter_schema=self.block_parameter_schema,
                    block_ast_schema=self.block_ast_schema,
                )
                try:
                    self._receiver_brace_control_projection_plan = (
                        receiver_brace_module.build_receiver_brace_control_plan(
                            self.source, root, self,
                        )
                    )
                except receiver_brace_module.ReceiverBraceControlError as error:
                    raise ProjectionError(str(error)) from error
            if self.elsif_chain_schema == "if-elsif-chain-v1":
                chain_module = _elsif_chain_projection_module()
                try:
                    self._elsif_chain_projection_plan = chain_module.build_elsif_chain_projection_plan(
                        self.source,
                        root,
                    )
                except chain_module.IfChainProjectionError as error:
                    raise ProjectionError(str(error)) from error
            elif self.return_while_mode is None and b"elsif" in self.source:
                # A real source chain needs its explicit selector.  Discovery
                # comes from immutable authored bytes, so comments, strings,
                # receiver members, and mutable candidate tags cannot grant
                # or hide this projection family.
                chain_module = _elsif_chain_projection_module()
                validation_module = chain_module._validation_module()
                try:
                    has_chain = validation_module.source_has_elsif_chain(self.source)
                except validation_module.IfChainWireError as error:
                    raise ProjectionError(str(error)) from error
                if has_chain:
                    raise ProjectionError(
                        "source-authenticated If/elsif projection requires an explicit if-elsif-chain-v1 selector"
                    )
            if self.loop_transfer_schema == _LOOP_TRANSFER_SCHEMA:
                module = _break_next_projection_module()
                try:
                    self._break_next_projection_plan = module.build_break_next_projection_plan(
                        self.source,
                        root,
                    )
                except module.BreakNextProjectionError as error:
                    raise ProjectionError(str(error)) from error
            if self._is_a_predicate_route == "ternary-expression":
                module = _ternary_expression_module()
                try:
                    self._direct_self_is_a_owner_plan = module.build_direct_self_is_a_owner_plan(self, root)
                except module.TernaryProjectionError as error:
                    raise ProjectionError(str(error)) from error
            if (
                self.unary_not_schema == _UNARY_NOT_SCHEMA
                and self.block_parameter_schema == "call-block-params-v1"
            ):
                self._not_call_block_ownership_plan = _build_not_call_block_ownership_plan(self, root)
            if self._empty_typed_hash_route is not None:
                try:
                    self._empty_typed_hash_projection_plan = (
                        _empty_typed_hash_module().build_empty_typed_hash_projection_plan(self, root)
                    )
                except _empty_typed_hash_module().EmptyTypedHashProjectionError as error:
                    raise ProjectionError(str(error)) from error
            if self._empty_typed_array_route is not None:
                try:
                    self._empty_typed_array_projection_plan = (
                        _empty_typed_array_module().build_empty_typed_array_projection_plan(self, root)
                    )
                except _empty_typed_array_module().EmptyTypedArrayProjectionError as error:
                    raise ProjectionError(str(error)) from error
            if (
                self._empty_typed_hash_route is None
                and self._empty_typed_array_route is None
                and self.visibility_multiline_signature_schema == _VISIBILITY_MULTILINE_SIGNATURE_SCHEMA
            ):
                self._visibility_multiline_signature_plan = _build_visibility_multiline_signature_plan(self, root)
            result = self._project_complete_root(root)
            named_call_plan = self._named_call_arguments_projection_plan
            if named_call_plan is not None:
                expected_refs = {
                    item.ref.get("ref") for item in named_call_plan.calls
                } | {
                    item.ref.get("ref") for item in named_call_plan.named_arguments
                }
                if any(type(ref) is not int or ref not in self.seen_refs for ref in expected_refs):
                    raise ProjectionError(
                        "named-call candidate refs were not all emitted by the complete-root projection"
                    )
            if (
                self.method_keyword_separator_schema == "method-keyword-separator-v1"
                and self._method_keyword_separator_markers_projected != 1
            ):
                raise ProjectionError(
                    "method-keyword-separator-v1 requires exactly one projected marker in the complete root"
                )
            return result
        finally:
            self._not_call_block_ownership_plan = None
            self._visibility_multiline_signature_plan = None
            self._empty_typed_hash_projection_plan = None
            self._empty_typed_array_projection_plan = None
            self._direct_self_is_a_owner_plan = None
            self._break_next_projection_plan = None
            self._elsif_chain_projection_plan = None
            self._receiver_brace_control_projection_plan = None
            self._assignment_rhs_if_projection_plan = None
            self._named_call_arguments_projection_plan = None
            self._function_control_flow_projection_plan = None
            self._implicit_method_call_block_projection_plan = None
            self._return_while_projection_plan = None
            self._generic_value_projection_plan = None
            self._method_keyword_separator_markers_projected = 0
            self._active_projection_root = None

    def _project_complete_root(self, root: dict[str, Any]) -> dict[str, Any]:
        if self.shorthand_block_schema == "receiver-shorthand-block-projection-v1":
            self._shorthand_projection_plan = _build_shorthand_projection_plan(self.source, root)
        if self.index_write_schema == _INDEX_WRITE_SCHEMA:
            self._index_write_projection_plan = _build_index_write_projection_plan(self.source, root, self)
        root_kind = self._child_kind(root)
        if (
            self.source_root_require_prefix_schema == _SOURCE_ROOT_REQUIRE_PREFIX_SCHEMA
            and root_kind != "Expressions"
        ):
            raise ProjectionError("source-root-require-prefix-v1 requires the complete top-level Expressions root")
        if root_kind == "FunctionDef":
            result = self.emit(root, context="function-root")
        elif root_kind in {"ModuleDef", "ClassDef"}:
            result = self.emit(root, context="nominal")
        elif root_kind == "Expressions":
            result = self._source_root_expressions(root)
        elif root_kind == "VisibilityModifier" and self.uses_full_ast_fields:
            if (
                self.visibility_receiver_method_schema == "visibility-receiver-method-v1" or
                self.visibility_receiver_class_variable_schema == "visibility-receiver-class-variable-v1"
            ):
                raise ProjectionError("visibility receiver MethodDef requires a direct nominal declaration owner")
            result = self.emit(
                root,
                context="nominal-root" if self.nominal_constant_schema == "nominal-constant-v1" else "nominal",
            )
        else:
            raise ProjectionError("SourceSpan root must be a FunctionDef, ModuleDef, or ClassDef")
        if self._shorthand_projection_plan is not None:
            expected_refs = self._shorthand_projection_plan.candidate_ref_ids
            observed_refs = frozenset(self.seen_refs)
            if observed_refs != expected_refs:
                missing = sorted(expected_refs - observed_refs)
                extra = sorted(observed_refs - expected_refs)
                raise ProjectionError(
                    f"receiver-shorthand candidate ref accounting mismatch: missing={missing} extra={extra}"
                )
            if expected_refs != frozenset(range(len(expected_refs))):
                raise ProjectionError("receiver-shorthand candidate refs must be dense from zero")
        if self._index_write_projection_plan is not None:
            try:
                self._index_write_projection_plan.validate_complete(self.seen_refs)
            except ValueError as error:
                raise ProjectionError(str(error)) from error
        if self._visibility_multiline_signature_plan is not None:
            try:
                self._visibility_multiline_signature_plan.validate_complete(self.seen_refs)
            except ValueError as error:
                raise ProjectionError(str(error)) from error
        if self._empty_typed_hash_projection_plan is not None:
            try:
                self._empty_typed_hash_projection_plan.validate_complete(self.seen_refs)
            except _empty_typed_hash_module().EmptyTypedHashProjectionError as error:
                raise ProjectionError(str(error)) from error
        if self._empty_typed_array_projection_plan is not None:
            try:
                self._empty_typed_array_projection_plan.validate_complete(self.seen_refs)
            except _empty_typed_array_module().EmptyTypedArrayProjectionError as error:
                raise ProjectionError(str(error)) from error
        if self._pin_location_replay_events:
            try:
                _pin_location_compat_module().apply_signed_decimal_replays(
                    result.node,
                    self.source,
                    self._pin_location_replay_events,
                )
            except ValueError as error:
                raise ProjectionError(str(error)) from error
        return {
            "ast": result.node,
            "projected_node_count": self.next_id,
            "derived": self.derived,
            "candidate_refs_seen": len(self.seen_refs),
            "candidate_ref_ids": sorted(self.seen_refs),
        }


def project_candidate_tree(
    source: bytes,
    root: dict[str, Any],
    *,
    shorthand_block_schema: str = "receiver-shorthand-block-projection-v1",
    def_field_schema: str = "call-block-full-ast-v1",
    ast_field_schema: str = "generic-types-v2",
) -> dict[str, Any]:
    """Project a candidate tree using only the isolated shorthand profile."""
    if shorthand_block_schema != "receiver-shorthand-block-projection-v1":
        raise ProjectionError(f"unknown shorthand-block projection schema: {shorthand_block_schema}")
    if def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2":
        raise ProjectionError(
            "receiver-shorthand-block-projection-v1 requires call-block-full-ast-v1 Def and generic-types-v2 AST schemas"
        )
    projector = SourceSpanProjector(
        source,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        shorthand_block_schema=shorthand_block_schema,
        floor_division_schema=_FLOOR_DIVISION_SCHEMA,
    )
    return projector.project(root)


def validate_pin_def_field_schema(ast: Any, schema: str) -> None:
    """Validate an explicitly selected pin Def field schema."""
    SourceSpanProjector.validate_pin_def_field_schema(ast, schema)


def first_difference(left: Any, right: Any, path: str = "$") -> str | None:
    if type(left) is not type(right):
        return f"{path}: type differs ({type(left).__name__} vs {type(right).__name__})"
    if isinstance(left, dict):
        if set(left) != set(right):
            return f"{path}: keys differ ({sorted(left)} vs {sorted(right)})"
        for key in sorted(left):
            difference = first_difference(left[key], right[key], f"{path}.{key}")
            if difference:
                return difference
        return None
    if isinstance(left, list):
        if len(left) != len(right):
            return f"{path}: list lengths differ ({len(left)} vs {len(right)})"
        for index, (a, b) in enumerate(zip(left, right)):
            difference = first_difference(a, b, f"{path}[{index}]")
            if difference:
                return difference
        return None
    if left != right:
        return f"{path}: {left!r} != {right!r}"
    return None


def compare_files(
    candidate_path: Path,
    fixture_path: Path,
    *,
    profile: str | None = None,
    is_a_predicate_schema: str | None = None,
    ternary_expression_schema: str | None = None,
    def_field_schema: str = "legacy-v1",
    ast_field_schema: str = "legacy-v1",
    empty_typed_hash_schema: str | None = None,
    empty_typed_array_schema: str | None = None,
    raw_char_literal_schema: str | None = None,
    method_keyword_separator_schema: str | None = None,
    block_parameter_schema: str | None = None,
    block_ast_schema: str | None = None,
    source_root_require_prefix_schema: str | None = None,
    nominal_if_else_schema: str | None = None,
    elsif_chain_schema: str | None = None,
    assignment_rhs_if_schema: str | None = None,
    nominal_unless_else_schema: str | None = None,
    unary_not_schema: str | None = None,
    loop_transfer_schema: str | None = None,
    case_schema: str | None = None,
    case_control_schema: str | None = None,
    property_schema: str | None = None,
    nominal_constant_schema: str | None = None,
    union_type_schema: str | None = None,
    method_ivar_assignment_schema: str | None = None,
    method_ivar_generic_parameter_schema: str | None = None,
    index_read_schema: str | None = None,
    visibility_receiver_method_schema: str | None = None,
    visibility_receiver_class_variable_schema: str | None = None,
    visibility_multiline_signature_schema: str | None = None,
    index_write_schema: str | None = None,
    floor_division_schema: str | None = None,
    named_call_arguments_schema: str | None = None,
    function_control_flow_schema: str | None = None,
    implicit_method_call_block_schema: str | None = None,
    tuple_literal_schema: str | None = None,
    generic_value_schema: str | None = None,
    return_while_mode: str | None = None,
) -> dict[str, Any]:
    tuple_selector_values = locals().copy()
    requested_tuple_literal_schema = tuple_literal_schema
    generic_value_selector = generic_value_schema
    generic_value_module = _generic_value_projection_module()
    try:
        generic_value_module.validate_selector(
            generic_value_selector,
            profile="source-span" if profile is None else profile,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            other_selectors={
                name: value
                for name, value in tuple_selector_values.items()
                if (name.endswith("_schema") or name == "return_while_mode")
                and name not in {
                    "generic_value_schema",
                    "def_field_schema",
                    "ast_field_schema",
                }
            },
        )
    except generic_value_module.GenericValueProjectionError as error:
        raise ProjectionError(str(error)) from error
    generic_value_schema = None
    # Existing profile validators consume a closed selector tuple. Validate
    # the new selector on its own exact route after loading the fixture profile.
    tuple_literal_schema = None
    selector_values = locals().copy()
    return_while_enabled = False
    if return_while_mode is not None:
        return_while_module = _return_while_projection_module()
        try:
            return_while_enabled = return_while_module.validate_profile(
                return_while_mode,
                "source-span" if profile is None else profile,
                def_field_schema,
                ast_field_schema,
                {
                    name: value
                    for name, value in selector_values.items()
                    if name.endswith("_schema")
                    and name not in {
                        "def_field_schema",
                        "ast_field_schema",
                    }
                },
            )
        except return_while_module.ReturnWhileProjectionError as error:
            raise ProjectionError(str(error)) from error
    implicit_method_call_block_selector = implicit_method_call_block_schema
    if implicit_method_call_block_selector is not None:
        implicit_method_call_block_module = _implicit_method_call_block_projection_module()
        try:
            implicit_method_call_block_module.validate_profile(
                implicit_method_call_block_selector,
                "source-span" if profile is None else profile,
                def_field_schema,
                ast_field_schema,
                block_parameter_schema,
                block_ast_schema,
                visibility_receiver_method_schema,
                function_control_flow_schema,
                {
                    name: value
                    for name, value in locals().items()
                    if name.endswith("_schema")
                    and name not in {
                        "implicit_method_call_block_schema",
                        "implicit_method_call_block_selector",
                        "function_control_flow_schema",
                        "def_field_schema",
                        "ast_field_schema",
                        "block_parameter_schema",
                        "block_ast_schema",
                        "visibility_receiver_method_schema",
                    }
                },
            )
        except implicit_method_call_block_module.ImplicitMethodCallBlockProjectionError as error:
            raise ProjectionError(str(error)) from error
        implicit_method_call_block_schema = None
    function_control_flow_selector = function_control_flow_schema
    if function_control_flow_selector is not None:
        function_control_flow_module = _function_control_flow_projection_module()
        try:
            function_control_flow_module.validate_function_control_flow_profile(
                function_control_flow_selector,
                "source-span" if profile is None else profile,
                def_field_schema,
                ast_field_schema,
                block_parameter_schema,
                block_ast_schema,
                visibility_receiver_method_schema,
                {
                    name: value
                    for name, value in locals().items()
                    if name.endswith("_schema")
                    and name not in {
                        "function_control_flow_schema",
                        "def_field_schema",
                        "ast_field_schema",
                        "block_parameter_schema",
                        "block_ast_schema",
                        "visibility_receiver_method_schema",
                    }
                },
            )
        except function_control_flow_module.FunctionControlFlowProjectionError as error:
            raise ProjectionError(str(error)) from error
    # Only the exact successor path above may compose the legacy six-field
    # Block/visibility route. All existing component guards continue to see a
    # null function selector and retain their closed contracts.
    function_control_flow_schema = None
    assignment_rhs_if_route = False
    if assignment_rhs_if_schema is not None:
        assignment_module = _assignment_rhs_if_projection_module()
        try:
            assignment_rhs_if_route = assignment_module.validate_profile_tuple(
                selector=assignment_rhs_if_schema,
                profile="source-span" if profile is None else profile,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                other_selectors={
                    "is_a_predicate_schema": is_a_predicate_schema,
                    "ternary_expression_schema": ternary_expression_schema,
                    "empty_typed_hash_schema": empty_typed_hash_schema,
                    "empty_typed_array_schema": empty_typed_array_schema,
                    "raw_char_literal_schema": raw_char_literal_schema,
                    "method_keyword_separator_schema": method_keyword_separator_schema,
                    "block_parameter_schema": block_parameter_schema,
                    "block_ast_schema": block_ast_schema,
                    "source_root_require_prefix_schema": source_root_require_prefix_schema,
                    "nominal_if_else_schema": nominal_if_else_schema,
                    "elsif_chain_schema": elsif_chain_schema,
                    "nominal_unless_else_schema": nominal_unless_else_schema,
                    "unary_not_schema": unary_not_schema,
                    "loop_transfer_schema": loop_transfer_schema,
                    "case_schema": case_schema,
                    "case_control_schema": case_control_schema,
                    "property_schema": property_schema,
                    "nominal_constant_schema": nominal_constant_schema,
                    "union_type_schema": union_type_schema,
                    "method_ivar_assignment_schema": method_ivar_assignment_schema,
                    "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                    "index_read_schema": index_read_schema,
                    "visibility_receiver_method_schema": visibility_receiver_method_schema,
                    "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                    "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                    "index_write_schema": index_write_schema,
                    "floor_division_schema": floor_division_schema,
                },
            )
        except assignment_module.AssignmentRhsIfProjectionError as error:
            raise ProjectionError(str(error)) from error
    chain_route = False
    if elsif_chain_schema is not None:
        chain_module = _elsif_chain_projection_module()
        try:
            chain_route = chain_module.validate_profile_tuple(
                selector=elsif_chain_schema,
                profile="source-span" if profile is None else profile,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                block_parameter_schema=block_parameter_schema,
                block_ast_schema=block_ast_schema,
                unary_not_schema=unary_not_schema,
                other_selectors={
                    "is_a_predicate_schema": is_a_predicate_schema,
                    "ternary_expression_schema": ternary_expression_schema,
                    "empty_typed_hash_schema": empty_typed_hash_schema,
                    "empty_typed_array_schema": empty_typed_array_schema,
                    "raw_char_literal_schema": raw_char_literal_schema,
                    "method_keyword_separator_schema": method_keyword_separator_schema,
                    "source_root_require_prefix_schema": source_root_require_prefix_schema,
                    "nominal_if_else_schema": nominal_if_else_schema,
                    "nominal_unless_else_schema": nominal_unless_else_schema,
                    "loop_transfer_schema": loop_transfer_schema,
                    "floor_division_schema": floor_division_schema,
                    "case_schema": case_schema,
                    "case_control_schema": case_control_schema,
                    "property_schema": property_schema,
                    "nominal_constant_schema": nominal_constant_schema,
                    "union_type_schema": union_type_schema,
                    "method_ivar_assignment_schema": method_ivar_assignment_schema,
                    "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                    "index_read_schema": index_read_schema,
                    "visibility_receiver_method_schema": visibility_receiver_method_schema,
                    "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                    "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                    "index_write_schema": index_write_schema,
                    "floor_division_schema": floor_division_schema,
                },
            )
        except chain_module.IfChainProjectionError as error:
            raise ProjectionError(str(error)) from error
    _validate_floor_division_schema_tuple(
        profile=profile,
        floor_division_schema=floor_division_schema,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
    )
    if loop_transfer_schema is not None:
        _validate_loop_transfer_schema_tuple(
            profile="source-span" if profile is None else profile,
            loop_transfer_schema=loop_transfer_schema,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            block_parameter_schema=block_parameter_schema,
            block_ast_schema=block_ast_schema,
            unary_not_schema=unary_not_schema,
            other_selectors={
                "is_a_predicate_schema": is_a_predicate_schema,
                "ternary_expression_schema": ternary_expression_schema,
                "empty_typed_hash_schema": empty_typed_hash_schema,
                "empty_typed_array_schema": empty_typed_array_schema,
                "raw_char_literal_schema": raw_char_literal_schema,
                "method_keyword_separator_schema": method_keyword_separator_schema,
                "source_root_require_prefix_schema": source_root_require_prefix_schema,
                "nominal_if_else_schema": nominal_if_else_schema,
                "nominal_unless_else_schema": nominal_unless_else_schema,
                "case_schema": case_schema,
                "case_control_schema": case_control_schema,
                "property_schema": property_schema,
                "nominal_constant_schema": nominal_constant_schema,
                "union_type_schema": union_type_schema,
                "method_ivar_assignment_schema": method_ivar_assignment_schema,
                "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                "index_read_schema": index_read_schema,
                "visibility_receiver_method_schema": visibility_receiver_method_schema,
                "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                "index_write_schema": index_write_schema,
            },
        )
    if raw_char_literal_schema is not None:
        raw_char_module = _raw_char_literal_module()
        try:
            raw_char_module.validate_profile_tuple(
                profile="source-span" if profile is None else profile,
                raw_char_literal_schema=raw_char_literal_schema,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                projection_profile=profile,
                other_selectors={
                    "is_a_predicate_schema": is_a_predicate_schema,
                    "ternary_expression_schema": ternary_expression_schema,
                    "empty_typed_hash_schema": empty_typed_hash_schema,
                    "empty_typed_array_schema": empty_typed_array_schema,
                    "block_parameter_schema": block_parameter_schema,
                    "block_ast_schema": block_ast_schema,
                    "source_root_require_prefix_schema": source_root_require_prefix_schema,
                    "nominal_if_else_schema": nominal_if_else_schema,
                    "nominal_unless_else_schema": nominal_unless_else_schema,
                    "unary_not_schema": unary_not_schema,
                    "case_schema": case_schema,
                    "case_control_schema": case_control_schema,
                    "property_schema": property_schema,
                    "nominal_constant_schema": nominal_constant_schema,
                    "union_type_schema": union_type_schema,
                    "method_ivar_assignment_schema": method_ivar_assignment_schema,
                    "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                    "index_read_schema": index_read_schema,
                    "visibility_receiver_method_schema": visibility_receiver_method_schema,
                    "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
                    "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                    "index_write_schema": index_write_schema,
                },
            )
        except raw_char_module.RawCharLiteralProjectionError as error:
            raise ProjectionError(str(error)) from error
    is_a_route: str | None = None
    ternary_route: str | None = None
    array_route: str | None = None
    hash_route: str | None = None
    hash_profile = profile
    hash_selectors: dict[str, Any] | None = None
    array_selectors = {
        "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
        "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
        "union_type_schema": union_type_schema,
        "method_ivar_assignment_schema": method_ivar_assignment_schema,
        "case_schema": case_schema,
        "case_control_schema": case_control_schema,
        "property_schema": property_schema,
        "nominal_constant_schema": nominal_constant_schema,
        "index_read_schema": index_read_schema,
        "visibility_receiver_method_schema": visibility_receiver_method_schema,
        "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
        "block_parameter_schema": block_parameter_schema,
        "block_ast_schema": block_ast_schema,
        "index_write_schema": index_write_schema,
        "source_root_require_prefix_schema": source_root_require_prefix_schema,
        "nominal_if_else_schema": nominal_if_else_schema,
        "nominal_unless_else_schema": nominal_unless_else_schema,
        "unary_not_schema": unary_not_schema,
        "shorthand_block_schema": None,
    }
    is_a_selectors = {
        "is_a_predicate_schema": is_a_predicate_schema,
        "def_field_schema": def_field_schema,
        "ast_field_schema": ast_field_schema,
        "union_type_schema": union_type_schema,
        "unary_not_schema": unary_not_schema,
        "case_schema": case_schema,
        "case_control_schema": case_control_schema,
        "property_schema": property_schema,
        "nominal_constant_schema": nominal_constant_schema,
        "index_read_schema": index_read_schema,
        "visibility_receiver_method_schema": visibility_receiver_method_schema,
        "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
        "shorthand_block_schema": None,
        "block_parameter_schema": block_parameter_schema,
        "block_ast_schema": block_ast_schema,
        "index_write_schema": index_write_schema,
        "source_root_require_prefix_schema": source_root_require_prefix_schema,
        "nominal_if_else_schema": nominal_if_else_schema,
        "nominal_unless_else_schema": nominal_unless_else_schema,
        "empty_typed_hash_schema": empty_typed_hash_schema,
        "empty_typed_array_schema": empty_typed_array_schema,
        "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
        "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
        "method_ivar_assignment_schema": method_ivar_assignment_schema,
    }
    ternary_selectors = {
        "ternary_expression_schema": ternary_expression_schema,
        **is_a_selectors,
    }
    if chain_route:
        fixture = json.loads(fixture_path.read_text())
        if fixture.get("profile") != "source-span":
            raise ProjectionError("if-elsif-chain-v1 requires a raw source-span fixture")
        validate_fixture_profile(
            fixture.get("profile"),
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            property_schema=property_schema,
            block_parameter_schema=block_parameter_schema,
            block_ast_schema=block_ast_schema,
            unary_not_schema=unary_not_schema,
            elsif_chain_schema=elsif_chain_schema,
        )
        profile_for_legacy_validation = fixture.get("profile")
    elif profile == _TERNARY_EXPRESSION_PROFILE or ternary_expression_schema is not None:
        if profile != _TERNARY_EXPRESSION_PROFILE:
            raise ProjectionError("an explicit ternary full-AST profile is required for ternary comparison")
        try:
            ternary_module = _ternary_expression_module()
            fixture = ternary_module.load_raw_fixture(fixture_path, expected_profile=profile)
            ternary_route = _validate_ternary_expression_profile(
                profile=profile,
                ternary_expression_schema=ternary_expression_schema,
                is_a_predicate_schema=is_a_predicate_schema,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                union_type_schema=union_type_schema,
                unary_not_schema=unary_not_schema,
                selectors=ternary_selectors,
            )
        except _ternary_expression_module().TernaryProjectionError as error:
            raise ProjectionError(str(error)) from error
        validate_fixture_profile(
            profile,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            is_a_predicate_schema=is_a_predicate_schema,
            ternary_expression_schema=ternary_expression_schema,
            empty_typed_hash_schema=empty_typed_hash_schema,
            empty_typed_array_schema=empty_typed_array_schema,
            property_schema=property_schema,
            union_type_schema=union_type_schema,
            unary_not_schema=unary_not_schema,
        )
        profile_for_legacy_validation = fixture.get("profile")
    elif profile == _IS_A_PREDICATE_PROFILE or is_a_predicate_schema is not None:
        if profile != _IS_A_PREDICATE_PROFILE:
            raise ProjectionError("an explicit IsA full-AST profile is required for IsA comparison")
        try:
            is_a_module = _is_a_predicate_module()
            fixture = is_a_module.load_raw_fixture(fixture_path, expected_profile=profile)
            is_a_route = _validate_is_a_predicate_profile(
                profile=profile,
                is_a_predicate_schema=is_a_predicate_schema,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                union_type_schema=union_type_schema,
                unary_not_schema=unary_not_schema,
                selectors=is_a_selectors,
            )
        except _is_a_predicate_module().IsAPredicateProjectionError as error:
            raise ProjectionError(str(error)) from error
        validate_fixture_profile(
            profile,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            is_a_predicate_schema=is_a_predicate_schema,
            empty_typed_hash_schema=empty_typed_hash_schema,
            empty_typed_array_schema=empty_typed_array_schema,
            property_schema=property_schema,
            nominal_constant_schema=nominal_constant_schema,
            union_type_schema=union_type_schema,
            method_ivar_assignment_schema=method_ivar_assignment_schema,
            method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
            index_read_schema=index_read_schema,
            visibility_receiver_method_schema=visibility_receiver_method_schema,
            visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
            shorthand_block_schema=None,
            block_parameter_schema=block_parameter_schema,
            block_ast_schema=block_ast_schema,
            index_write_schema=index_write_schema,
            source_root_require_prefix_schema=source_root_require_prefix_schema,
            nominal_if_else_schema=nominal_if_else_schema,
            nominal_unless_else_schema=nominal_unless_else_schema,
            unary_not_schema=unary_not_schema,
            case_schema=case_schema,
            case_control_schema=case_control_schema,
            visibility_multiline_signature_schema=visibility_multiline_signature_schema,
        )
        profile_for_legacy_validation = fixture.get("profile")
    elif profile in {_EMPTY_TYPED_ARRAY_PROFILE, _EMPTY_TYPED_ARRAY_CONSUMER_PROFILE} or empty_typed_array_schema is not None:
        if profile not in {_EMPTY_TYPED_ARRAY_PROFILE, _EMPTY_TYPED_ARRAY_CONSUMER_PROFILE}:
            raise ProjectionError("an explicit projection profile is required for empty typed-Array comparison")
        try:
            array_module = _empty_typed_array_module()
            fixture, _ = array_module.load_derived_fixture(fixture_path)
            if fixture.get("projection_profile") != profile:
                raise ProjectionError("derived empty typed-Array fixture profile does not match the explicit selector")
            array_route = array_module.validate_profile_tuple(
                profile=profile,
                empty_typed_array_schema=empty_typed_array_schema,
                empty_typed_hash_schema=empty_typed_hash_schema,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                selectors=array_selectors,
            )
        except _empty_typed_array_module().EmptyTypedArrayProjectionError as error:
            raise ProjectionError(str(error)) from error
        validate_fixture_profile(
            profile,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            empty_typed_hash_schema=empty_typed_hash_schema,
            empty_typed_array_schema=empty_typed_array_schema,
            property_schema=property_schema,
            nominal_constant_schema=nominal_constant_schema,
            union_type_schema=union_type_schema,
            method_ivar_assignment_schema=method_ivar_assignment_schema,
            method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
            index_read_schema=index_read_schema,
            visibility_receiver_method_schema=visibility_receiver_method_schema,
            visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
            block_parameter_schema=block_parameter_schema,
            block_ast_schema=block_ast_schema,
            index_write_schema=index_write_schema,
            case_schema=case_schema,
            case_control_schema=case_control_schema,
            source_root_require_prefix_schema=source_root_require_prefix_schema,
            nominal_if_else_schema=nominal_if_else_schema,
            nominal_unless_else_schema=nominal_unless_else_schema,
            unary_not_schema=unary_not_schema,
            shorthand_block_schema=None,
            visibility_multiline_signature_schema=visibility_multiline_signature_schema,
        )
        profile_for_legacy_validation = fixture.get("profile")
    elif profile == _EMPTY_TYPED_HASH_PROFILE or empty_typed_hash_schema is not None:
        if profile != _EMPTY_TYPED_HASH_PROFILE:
            raise ProjectionError("an explicit projection profile is required for empty typed-hash comparison")
        try:
            _, fixture = _empty_typed_hash_module().load_derived_fixture(
                fixture_path,
                expected_profile=profile,
            )
        except _empty_typed_hash_module().EmptyTypedHashProjectionError as error:
            raise ProjectionError(str(error)) from error
        hash_selectors = {
            "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
            "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
            "union_type_schema": union_type_schema,
            "method_ivar_assignment_schema": method_ivar_assignment_schema,
            "case_schema": case_schema,
            "case_control_schema": case_control_schema,
            "property_schema": property_schema,
            "nominal_constant_schema": nominal_constant_schema,
            "index_read_schema": index_read_schema,
            "visibility_receiver_method_schema": visibility_receiver_method_schema,
            "visibility_receiver_class_variable_schema": visibility_receiver_class_variable_schema,
            "block_parameter_schema": block_parameter_schema,
            "block_ast_schema": block_ast_schema,
            "index_write_schema": index_write_schema,
            "source_root_require_prefix_schema": source_root_require_prefix_schema,
            "nominal_if_else_schema": nominal_if_else_schema,
            "unary_not_schema": unary_not_schema,
            "shorthand_block_schema": None,
        }
        try:
            hash_route = _empty_typed_hash_module().validate_profile_tuple(
                profile=profile,
                empty_typed_hash_schema=empty_typed_hash_schema,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                selectors={
                    name: value for name, value in hash_selectors.items()
                    if name in {
                        "visibility_multiline_signature_schema", "method_ivar_generic_parameter_schema",
                        "union_type_schema", "method_ivar_assignment_schema",
                    }
                },
            )
            _validate_no_other_empty_hash_selectors(hash_selectors)
        except _empty_typed_hash_module().EmptyTypedHashProjectionError as error:
            raise ProjectionError(str(error)) from error
        # Run the public fixture validator on the declared explicit profile
        # before legacy validations are bypassed for this composed tuple.
        validate_fixture_profile(
            profile,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            empty_typed_hash_schema=empty_typed_hash_schema,
            **hash_selectors,
        )
        profile_for_legacy_validation = fixture.get("profile")
    else:
        fixture = json.loads(fixture_path.read_text())
        if "projection_profile" in fixture or "parent_raw_sha256" in fixture:
            raise ProjectionError(
                "derived empty typed-hash fixtures require their explicit projection profile and selector tuple"
            )
        if profile is not None and profile != fixture.get("profile"):
            raise ProjectionError("explicit projection profile does not match the raw fixture profile")
        profile_for_legacy_validation = fixture.get("profile")
    tuple_module = _tuple_literal_projection_module()
    try:
        tuple_module.validate_selector(
            requested_tuple_literal_schema,
            profile=profile_for_legacy_validation,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            property_schema=property_schema,
            nominal_constant_schema=nominal_constant_schema,
            other_selectors={
                name: value
                for name, value in tuple_selector_values.items()
                if (name.endswith("_schema") or name == "return_while_mode")
                and name not in {
                    "tuple_literal_schema",
                    "def_field_schema",
                    "ast_field_schema",
                    "property_schema",
                    "nominal_constant_schema",
                }
            },
        )
    except tuple_module.TupleLiteralProjectionError as error:
        raise ProjectionError(str(error)) from error
    if implicit_method_call_block_selector is not None and profile_for_legacy_validation != "source-span":
        raise ProjectionError("implicit method-call Block selector requires the raw source-span fixture profile")
    candidate = json.loads(candidate_path.read_text())
    if requested_tuple_literal_schema is None:
        if "tuple_literal_schema" in candidate:
            raise ProjectionError(
                "TupleLiteral candidate wire selector requires explicit --tuple-literal-schema selection"
            )
    elif candidate.get("tuple_literal_schema") != requested_tuple_literal_schema:
        raise ProjectionError(
            "candidate wire must declare the selected tuple-full-ast-v1 schema"
        )
    case_visibility_enabled = _is_exact_source_span_case_visibility_method_composition(
        profile=profile_for_legacy_validation,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        visibility_receiver_method_schema=visibility_receiver_method_schema,
        case_schema=case_schema,
        return_while_mode=return_while_mode,
        other_selectors=_case_visibility_other_schema_selectors(selector_values),
    )
    named_call_visibility_enabled = _is_exact_source_span_named_call_visibility_method_composition(
        profile=profile_for_legacy_validation,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        named_call_arguments_schema=named_call_arguments_schema,
        visibility_receiver_method_schema=visibility_receiver_method_schema,
        return_while_mode=return_while_mode,
        other_selectors=_named_call_visibility_other_schema_selectors(selector_values),
    )
    if assignment_rhs_if_route or chain_route or ternary_route is not None or is_a_route is not None or array_route is not None or hash_route is not None:
        visibility_enabled = False
    else:
        visibility_enabled = case_visibility_enabled or named_call_visibility_enabled or _validate_visibility_multiline_signature_schema(
            profile=profile_for_legacy_validation,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            visibility_multiline_signature_schema=visibility_multiline_signature_schema,
            union_type_schema=union_type_schema,
            method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
            case_schema=case_schema,
            case_control_schema=case_control_schema,
            property_schema=property_schema,
            nominal_constant_schema=nominal_constant_schema,
            method_ivar_assignment_schema=method_ivar_assignment_schema,
            index_read_schema=index_read_schema,
            visibility_receiver_method_schema=visibility_receiver_method_schema,
            visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
            shorthand_block_schema=None,
            block_parameter_schema=block_parameter_schema,
            block_ast_schema=block_ast_schema,
            index_write_schema=index_write_schema,
            source_root_require_prefix_schema=source_root_require_prefix_schema,
            nominal_if_else_schema=nominal_if_else_schema,
            unary_not_schema=unary_not_schema,
        )
    if assignment_rhs_if_route:
        validate_fixture_profile(
            fixture.get("profile"),
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            property_schema=property_schema,
            assignment_rhs_if_schema=assignment_rhs_if_schema,
        )
    elif chain_route or ternary_route is not None or is_a_route is not None or array_route is not None or hash_route is not None:
        pass
    elif visibility_enabled:
        validate_fixture_profile(
            fixture.get("profile"),
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            property_schema=property_schema,
            nominal_constant_schema=nominal_constant_schema,
            union_type_schema=union_type_schema,
            method_ivar_assignment_schema=method_ivar_assignment_schema,
            method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
            index_read_schema=index_read_schema,
            visibility_receiver_method_schema=(
                None if named_call_visibility_enabled else visibility_receiver_method_schema
            ),
            visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
            block_parameter_schema=block_parameter_schema,
            block_ast_schema=block_ast_schema,
            index_write_schema=index_write_schema,
            case_schema=case_schema,
            case_control_schema=case_control_schema,
            source_root_require_prefix_schema=source_root_require_prefix_schema,
            nominal_if_else_schema=nominal_if_else_schema,
            unary_not_schema=unary_not_schema,
            visibility_multiline_signature_schema=visibility_multiline_signature_schema,
        )
    else:
        _validate_block_ast_schema(
            profile=fixture.get("profile"),
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            block_parameter_schema=block_parameter_schema,
            block_ast_schema=block_ast_schema,
            unary_not_schema=unary_not_schema,
            property_schema=property_schema,
            nominal_constant_schema=nominal_constant_schema,
            union_type_schema=union_type_schema,
            method_ivar_assignment_schema=method_ivar_assignment_schema,
            method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
            index_read_schema=index_read_schema,
            visibility_receiver_method_schema=visibility_receiver_method_schema,
            visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
            index_write_schema=index_write_schema,
            case_schema=case_schema,
            case_control_schema=case_control_schema,
            shorthand_block_schema=None,
            source_root_require_prefix_schema=source_root_require_prefix_schema,
            nominal_if_else_schema=nominal_if_else_schema,
            other_selectors=_unrelated_schema_selectors(locals()),
        )
        _validate_index_write_schema_tuple(
            profile=fixture.get("profile"),
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            property_schema=property_schema,
            nominal_constant_schema=nominal_constant_schema,
            union_type_schema=union_type_schema,
            method_ivar_assignment_schema=method_ivar_assignment_schema,
            method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
            index_read_schema=index_read_schema,
            visibility_receiver_method_schema=visibility_receiver_method_schema,
            visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
            block_parameter_schema=block_parameter_schema,
            case_schema=case_schema,
            case_control_schema=case_control_schema,
            shorthand_block_schema=None,
            index_write_schema=index_write_schema,
        )
        _validate_source_root_require_prefix_schema(
            profile=fixture.get("profile"),
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            property_schema=property_schema,
            nominal_constant_schema=nominal_constant_schema,
            union_type_schema=union_type_schema,
            method_ivar_assignment_schema=method_ivar_assignment_schema,
            method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
            index_read_schema=index_read_schema,
            visibility_receiver_method_schema=visibility_receiver_method_schema,
            visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
            block_parameter_schema=block_parameter_schema,
            index_write_schema=index_write_schema,
            case_schema=case_schema,
            case_control_schema=case_control_schema,
            shorthand_block_schema=None,
            source_root_require_prefix_schema=source_root_require_prefix_schema,
            nominal_if_else_schema=nominal_if_else_schema,
            unary_not_schema=unary_not_schema,
        )
        _validate_unary_not_schema(
            profile=fixture.get("profile"),
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            property_schema=property_schema,
            nominal_constant_schema=nominal_constant_schema,
            union_type_schema=union_type_schema,
            method_ivar_assignment_schema=method_ivar_assignment_schema,
            method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
            index_read_schema=index_read_schema,
            visibility_receiver_method_schema=visibility_receiver_method_schema,
            visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
            block_parameter_schema=block_parameter_schema,
            index_write_schema=index_write_schema,
            case_schema=case_schema,
            case_control_schema=case_control_schema,
            shorthand_block_schema=None,
            source_root_require_prefix_schema=source_root_require_prefix_schema,
            nominal_if_else_schema=nominal_if_else_schema,
            unary_not_schema=unary_not_schema,
        )
        ast_field_schema, block_parameter_schema = _normalize_block_parameter_schema(
            ast_field_schema, block_parameter_schema,
        )
        validate_fixture_profile(
            fixture.get("profile"),
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            property_schema=property_schema,
            nominal_constant_schema=nominal_constant_schema,
            union_type_schema=union_type_schema,
            method_ivar_assignment_schema=method_ivar_assignment_schema,
            method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
            index_read_schema=index_read_schema,
            visibility_receiver_method_schema=visibility_receiver_method_schema,
            visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
            block_parameter_schema=block_parameter_schema,
            block_ast_schema=block_ast_schema,
            index_write_schema=index_write_schema,
            case_schema=case_schema,
            case_control_schema=case_control_schema,
            source_root_require_prefix_schema=source_root_require_prefix_schema,
            nominal_if_else_schema=nominal_if_else_schema,
            unary_not_schema=unary_not_schema,
            generic_value_schema=generic_value_selector,
        )
        if block_parameter_schema is not None and (case_schema is not None or case_control_schema is not None):
            raise ProjectionError("call-block-params-v1 does not combine Case owner selectors")
        if index_read_schema is not None and (
            case_schema is not None or case_control_schema is not None
        ):
            raise ProjectionError("index-read-v1 does not combine Case owner selectors")
        if (
            fixture.get("profile") in {
                "property-nominal-full-ast-v1", "nominal-constant-full-ast-v1", "union-type-full-ast-v1",
                "visibility-receiver-method-full-ast-v1", "visibility-receiver-class-variable-full-ast-v1",
            _VISIBILITY_MULTILINE_SIGNATURE_PROFILE,
            }
            and (type(fixture.get("schema")) is not int or fixture.get("schema") != 1)
        ):
            raise ProjectionError(f"{fixture.get('profile')} fixture requires schema 1")
        if ast_field_schema == "generic-types-v1" and def_field_schema != "shared-types-v1":
            raise ProjectionError("generic-types-v1 requires the shared-types-v1 Def field schema")
        if ast_field_schema == "generic-types-v2" and def_field_schema != "call-block-full-ast-v1" and not (
            def_field_schema == "shared-types-v1" and
            (union_type_schema == "union-type-v1" or index_read_schema == "index-read-v1")
        ):
            raise ProjectionError("generic-types-v2 requires the call-block-full-ast-v1 Def field schema")
        if case_schema not in {None, "case-when-full-ast-v1"}:
            raise ProjectionError(f"unknown Case projection schema: {case_schema}")
        if case_schema is not None and (
            def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "call-block-full-ast-v1"
        ):
            raise ProjectionError("case-when-full-ast-v1 requires call-block-full-ast-v1 Def and AST schemas")
        if case_control_schema not in {None, "case-when-control-full-ast-v1"}:
            raise ProjectionError(f"unknown Case-control projection schema: {case_control_schema}")
        if case_control_schema is not None and (
            case_schema != "case-when-full-ast-v1"
            or def_field_schema != "call-block-full-ast-v1"
            or ast_field_schema != "call-block-full-ast-v1"
        ):
            raise ProjectionError(
                "case-when-control-full-ast-v1 requires case-when-full-ast-v1 and call-block-full-ast-v1 Def/AST schemas"
            )
        if property_schema not in {None, "property-nominal-v1"}:
            raise ProjectionError(f"unknown Property projection schema: {property_schema}")
        if property_schema is not None and (
            def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2"
        ):
            raise ProjectionError(
                "property-nominal-v1 requires generic-types-v2 AST and call-block-full-ast-v1 Def schemas"
            )
        if nominal_constant_schema not in {None, "nominal-constant-v1"}:
            raise ProjectionError(f"unknown nominal constant projection schema: {nominal_constant_schema}")
        if nominal_constant_schema is not None and (
            property_schema != "property-nominal-v1" or
            def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2"
        ):
            raise ProjectionError(
                "nominal-constant-v1 requires property-nominal-v1 with generic-types-v2 AST "
                "and call-block-full-ast-v1 Def schemas"
            )
        if union_type_schema not in {None, "union-type-v1"}:
            raise ProjectionError(f"unknown union type projection schema: {union_type_schema}")
        if union_type_schema is not None and (
            property_schema is not None or nominal_constant_schema is not None or case_schema is not None or
            def_field_schema != "shared-types-v1" or ast_field_schema != "generic-types-v2"
        ):
            raise ProjectionError(
                "union-type-v1 requires shared-types-v1 Def and generic-types-v2 AST schemas "
                "without other owner selectors"
            )
        if method_ivar_assignment_schema not in {None, "method-ivar-assignment-v1"}:
            raise ProjectionError(
                f"unknown method instance-variable assignment projection schema: {method_ivar_assignment_schema}"
            )
        if method_ivar_assignment_schema is not None and (
            property_schema is not None or nominal_constant_schema is not None or union_type_schema is not None or
            case_schema is not None or case_control_schema is not None or
            def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2"
        ):
            raise ProjectionError(
                "method-ivar-assignment-v1 requires call-block-full-ast-v1 Def and generic-types-v2 AST "
                "schemas without other owner selectors"
            )
        if method_ivar_generic_parameter_schema not in {None, "method-ivar-generic-parameter-v1"}:
            raise ProjectionError(
                "unknown method instance-variable Generic parameter projection schema: "
                f"{method_ivar_generic_parameter_schema}"
            )
        if method_ivar_generic_parameter_schema is not None and (
            property_schema is not None or nominal_constant_schema is not None or union_type_schema is not None or
            method_ivar_assignment_schema is not None or case_schema is not None or case_control_schema is not None or
            def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2"
        ):
            raise ProjectionError(
                "method-ivar-generic-parameter-v1 requires call-block-full-ast-v1 Def and "
                "generic-types-v2 AST schemas without other owner selectors"
            )
        if visibility_receiver_method_schema is not None and (
            property_schema is not None or nominal_constant_schema is not None or union_type_schema is not None or
            method_ivar_assignment_schema is not None or method_ivar_generic_parameter_schema is not None or
            index_read_schema is not None or
            (case_schema is not None and not case_visibility_enabled) or case_control_schema is not None or
            def_field_schema != "call-block-full-ast-v1" or
            (ast_field_schema != "generic-types-v2" and not case_visibility_enabled)
        ):
            raise ProjectionError(
                "visibility-receiver-method-v1 requires call-block-full-ast-v1 Def and "
                "generic-types-v2 AST schemas without other owner selectors or the exact Case composition"
            )
        if visibility_receiver_class_variable_schema is not None and (
            visibility_receiver_method_schema is not None or property_schema is not None or
            nominal_constant_schema is not None or union_type_schema is not None or
            method_ivar_assignment_schema is not None or method_ivar_generic_parameter_schema is not None or
            index_read_schema is not None or case_schema is not None or case_control_schema is not None or
            def_field_schema != "call-block-full-ast-v1" or ast_field_schema != "generic-types-v2"
        ):
            raise ProjectionError(
                "visibility-receiver-class-variable-v1 requires call-block-full-ast-v1 Def and "
                "generic-types-v2 AST schemas without other owner selectors"
            )
    source = fixture["source"].encode("utf-8")
    if hashlib.sha256(source).hexdigest() != fixture["source_sha256"]:
        raise ProjectionError("fixture source SHA does not match its declared digest")
    if fixture["pin"].get("commit") != "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef" or fixture["pin"].get("parse_mode") != "Normal":
        raise ProjectionError("fixture pin lineage does not match the admitted S0 oracle")
    receiver_brace_module = _receiver_brace_control_module()
    try:
        has_receiver_brace_control = receiver_brace_module.source_has_receiver_brace_control(source)
    except receiver_brace_module.ReceiverBraceControlError as error:
        raise ProjectionError(str(error)) from error
    if has_receiver_brace_control:
        _require_receiver_brace_control_selector(
            profile=profile if profile is not None else fixture.get("profile"),
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            block_parameter_schema=block_parameter_schema,
            block_ast_schema=block_ast_schema,
        )
    if elsif_chain_schema is None and not return_while_enabled:
        chain_module = _elsif_chain_projection_module()
        validation_module = chain_module._validation_module()
        try:
            has_chain = validation_module.source_has_elsif_chain(source)
        except validation_module.IfChainWireError as error:
            raise ProjectionError(str(error)) from error
        if has_chain:
            raise ProjectionError(
                "source-authenticated If/elsif projection requires an explicit if-elsif-chain-v1 selector"
            )
    if assignment_rhs_if_schema is None:
        assignment_module = _assignment_rhs_if_projection_module()
        try:
            if assignment_module.source_has_nominal_assignment_rhs_if(source):
                raise ProjectionError(
                    "source-authenticated assignment-RHS If projection requires an explicit assignment-rhs-if-v1 selector"
                )
        except assignment_module.AssignmentRhsIfProjectionError as error:
            raise ProjectionError(str(error)) from error
    SourceSpanProjector.validate_pin_def_field_schema(fixture["pin"].get("ast"), def_field_schema)
    SourceSpanProjector.validate_pin_ast_field_schema(
        fixture["pin"].get("ast"),
        ast_field_schema,
        block_parameter_schema=block_parameter_schema,
        block_ast_schema=block_ast_schema,
        assignment_rhs_if_schema=assignment_rhs_if_schema,
        case_control_schema=case_control_schema,
        nominal_if_else_schema=nominal_if_else_schema,
        elsif_chain_schema=elsif_chain_schema,
        nominal_unless_else_schema=nominal_unless_else_schema,
        unary_not_schema=unary_not_schema,
        is_a_predicate_schema=is_a_predicate_schema,
        ternary_expression_schema=ternary_expression_schema,
        raw_char_literal_schema=raw_char_literal_schema,
        method_keyword_separator_schema=method_keyword_separator_schema,
        function_control_flow_schema=function_control_flow_selector,
        loop_transfer_schema=loop_transfer_schema,
        tuple_literal_schema=requested_tuple_literal_schema,
        source_length=len(source),
        source_bytes=source,
        return_while_mode=return_while_mode,
        defer_return_while=return_while_enabled,
    )
    if candidate.get("schema") != 1 or candidate.get("candidate") != "AdamasV2":
        raise ProjectionError("candidate wire document has an unsupported schema")
    if generic_value_selector is None:
        if "generic_value_schema" in candidate:
            raise ProjectionError(
                "GenericApplication candidate wire selector requires explicit --generic-value-schema selection"
            )
    elif candidate.get("generic_value_schema") != generic_value_selector:
        raise ProjectionError("candidate wire must declare the selected generic-value-v1 schema")
    if block_parameter_schema is not None:
        if candidate.get("ast_field_schema") != _BLOCK_PARAMETER_SCHEMA:
            raise ProjectionError("candidate wire must declare ast_field_schema call-block-params-v1")
    elif candidate.get("ast_field_schema") == _BLOCK_PARAMETER_SCHEMA:
        raise ProjectionError("call-block-params-v1 candidate wire requires its explicit AST schema selector")
    rows = candidate.get("cases")
    if not isinstance(rows, list) or len(rows) != 1 or rows[0].get("name") != "source-span":
        raise ProjectionError("candidate must return exactly the SourceSpan fixture row")
    row = rows[0]
    if row.get("status") != "Complete" or not isinstance(row.get("tree"), dict):
        raise ProjectionError("the projection applies only to a real Complete candidate tree")
    if row["tree"].get("source_sha256") != fixture["source_sha256"]:
        raise ProjectionError("candidate tree source identity differs from the frozen fixture")
    projector_profile = (
        hash_profile if hash_route is not None else
        profile if array_route is not None or is_a_route is not None or ternary_route is not None else fixture.get("profile", "source-span")
    )
    named_calls = _named_call_arguments_projection_module()
    try:
        named_calls.validate_legacy_named_call_arguments_selector(
            named_call_arguments_schema,
            profile="source-span" if projector_profile is None else projector_profile,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            other_selectors={
                name: value
                for name, value in locals().items()
                if name.endswith("_schema")
                and name not in {"named_call_arguments_schema", "def_field_schema", "ast_field_schema"}
            },
        )
    except named_calls.NamedCallProjectionError as error:
        raise ProjectionError(str(error)) from error
    projector = SourceSpanProjector(
        source,
        def_field_schema=def_field_schema,
        ast_field_schema=ast_field_schema,
        case_schema=case_schema,
        case_control_schema=case_control_schema,
        property_schema=property_schema,
        nominal_constant_schema=nominal_constant_schema,
        union_type_schema=union_type_schema,
        method_ivar_assignment_schema=method_ivar_assignment_schema,
        method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
        index_read_schema=index_read_schema,
        visibility_receiver_method_schema=visibility_receiver_method_schema,
        visibility_receiver_class_variable_schema=visibility_receiver_class_variable_schema,
        block_parameter_schema=block_parameter_schema,
        block_ast_schema=block_ast_schema,
        index_write_schema=index_write_schema,
        source_root_require_prefix_schema=source_root_require_prefix_schema,
        nominal_if_else_schema=nominal_if_else_schema,
        elsif_chain_schema=elsif_chain_schema,
        nominal_unless_else_schema=nominal_unless_else_schema,
        unary_not_schema=unary_not_schema,
        is_a_predicate_schema=is_a_predicate_schema if is_a_route is not None or ternary_route is not None else None,
        ternary_expression_schema=ternary_expression_schema if ternary_route is not None else None,
        visibility_multiline_signature_schema=visibility_multiline_signature_schema,
        empty_typed_hash_schema=(
            empty_typed_hash_schema
            if hash_route is not None or array_route == "inventory"
            else None
        ),
        empty_typed_array_schema=empty_typed_array_schema if array_route is not None else None,
        raw_char_literal_schema=raw_char_literal_schema,
        method_keyword_separator_schema=method_keyword_separator_schema,
        loop_transfer_schema=loop_transfer_schema,
        floor_division_schema=floor_division_schema,
        named_call_arguments_schema=named_call_arguments_schema,
        function_control_flow_schema=function_control_flow_selector,
        implicit_method_call_block_schema=implicit_method_call_block_selector,
        tuple_literal_schema=requested_tuple_literal_schema,
        generic_value_schema=generic_value_selector,
        return_while_mode=return_while_mode,
        assignment_rhs_if_schema=assignment_rhs_if_schema,
        profile=projector_profile,
    )
    candidate_root = row["tree"]["root"]
    return_while_plan = None
    if return_while_enabled:
        return_while_module = _return_while_projection_module()
        chain_plan = None
        chain_module = _elsif_chain_projection_module()
        try:
            validation_module = chain_module._validation_module()
        except chain_module.IfChainProjectionError as error:
            raise ProjectionError(str(error)) from error
        try:
            has_chain = validation_module.source_has_elsif_chain(source)
            if has_chain:
                chain_plan = chain_module.build_elsif_chain_projection_plan(source, candidate_root)
            return_while_plan = return_while_module.build_return_while_projection_plan(
                source,
                candidate_root,
                chain_plan=chain_plan,
                mode=return_while_mode,
            )
        except validation_module.IfChainWireError as error:
            raise ProjectionError(str(error)) from error
        except chain_module.IfChainProjectionError as error:
            raise ProjectionError(str(error)) from error
        except return_while_module.ReturnWhileProjectionError as error:
            raise ProjectionError(str(error)) from error
    result = projector.project(
        candidate_root,
        return_while_plan=return_while_plan,
    )
    if return_while_enabled:
        SourceSpanProjector.validate_pin_ast_field_schema(
            fixture["pin"].get("ast"),
            ast_field_schema,
            source_bytes=source,
            return_while_mode=return_while_mode,
            return_while_plan=return_while_plan,
            candidate_root=candidate_root,
        )
    expected_candidate_nodes = row["tree"].get("node_count")
    if type(expected_candidate_nodes) is not int or result["candidate_refs_seen"] != expected_candidate_nodes:
        raise ProjectionError(
            f"candidate structural accounting saw {result['candidate_refs_seen']} refs; tree reports {expected_candidate_nodes}"
        )
    expected_ref_ids = set(range(expected_candidate_nodes))
    observed_ref_ids = set(result["candidate_ref_ids"])
    if observed_ref_ids != expected_ref_ids:
        missing = sorted(expected_ref_ids - observed_ref_ids)
        extra = sorted(observed_ref_ids - expected_ref_ids)
        raise ProjectionError(f"candidate ref accounting mismatch: missing={missing} extra={extra}")
    expected = fixture["pin"]["ast"]
    difference = first_difference(result["ast"], expected)
    if difference:
        raise ProjectionError(difference)
    expected_count = fixture["pin"]["node_count"]
    if result["projected_node_count"] != expected_count:
        raise ProjectionError(f"projected {result['projected_node_count']} pin nodes; fixture requires {expected_count}")
    return result


def main() -> int:
    import argparse

    parser = argparse.ArgumentParser()
    parser.add_argument("candidate", type=Path)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("--profile", default=None)
    parser.add_argument(
        "--empty-typed-hash-schema",
        choices=(_EMPTY_TYPED_HASH_SCHEMA,),
        default=None,
    )
    parser.add_argument(
        "--empty-typed-array-schema",
        choices=(_EMPTY_TYPED_ARRAY_SCHEMA,),
        default=None,
    )
    parser.add_argument(
        "--def-field-schema",
        choices=tuple(SourceSpanProjector._DEF_FIELD_SCHEMAS),
        default="legacy-v1",
    )
    parser.add_argument(
        "--ast-field-schema",
        choices=(*tuple(SourceSpanProjector._AST_FIELD_SCHEMAS), _BLOCK_PARAMETER_SCHEMA),
        default="legacy-v1",
    )
    parser.add_argument(
        "--block-parameter-schema",
        choices=(_BLOCK_PARAMETER_SCHEMA,),
    )
    parser.add_argument(
        "--block-ast-schema",
        choices=(_BLOCK_AST_SCHEMA,),
    )
    parser.add_argument("--case-schema", choices=("case-when-full-ast-v1",))
    parser.add_argument("--case-control-schema", choices=("case-when-control-full-ast-v1",))
    parser.add_argument("--property-schema", choices=("property-nominal-v1",))
    parser.add_argument("--nominal-constant-schema", choices=("nominal-constant-v1",))
    parser.add_argument("--tuple-literal-schema", choices=(_TUPLE_LITERAL_SCHEMA,))
    parser.add_argument(
        "--generic-value-schema",
        choices=("generic-value-v1",),
        help="explicit method-owned GenericApplication value projection capability",
    )
    parser.add_argument("--union-type-schema", choices=("union-type-v1",))
    parser.add_argument("--method-ivar-assignment-schema", choices=("method-ivar-assignment-v1",))
    parser.add_argument(
        "--method-ivar-generic-parameter-schema",
        choices=("method-ivar-generic-parameter-v1",),
    )
    parser.add_argument("--index-read-schema", choices=("index-read-v1",))
    parser.add_argument("--index-write-schema", choices=("index-write-v1",))
    parser.add_argument(
        "--source-root-require-prefix-schema",
        choices=(_SOURCE_ROOT_REQUIRE_PREFIX_SCHEMA,),
    )
    parser.add_argument(
        "--nominal-if-else-schema",
        choices=(_NOMINAL_IF_ELSE_SCHEMA,),
    )
    parser.add_argument(
        "--function-control-flow-schema",
        choices=("source-span-function-if-while-v1",),
    )
    parser.add_argument(
        "--implicit-method-call-block-schema",
        choices=("source-span-method-implicit-call-block-v1",),
    )
    parser.add_argument(
        "--return-while-method",
        choices=(
            "return-while-method-v1",
            "return-while-method-index-read-v1",
        ),
    )
    parser.add_argument(
        "--nominal-unless-else-schema",
        choices=("nominal-unless-else-v1",),
    )
    parser.add_argument(
        "--unary-not-schema",
        choices=(_UNARY_NOT_SCHEMA,),
    )
    parser.add_argument(
        "--loop-transfer-schema",
        choices=(_LOOP_TRANSFER_SCHEMA,),
    )
    parser.add_argument(
        "--floor-division-schema",
        choices=(_FLOOR_DIVISION_SCHEMA,),
    )
    parser.add_argument(
        "--is-a-predicate-schema",
        choices=(_IS_A_PREDICATE_SCHEMA,),
    )
    parser.add_argument(
        "--visibility-receiver-method-schema",
        choices=("visibility-receiver-method-v1",),
    )
    parser.add_argument(
        "--visibility-receiver-class-variable-schema",
        choices=("visibility-receiver-class-variable-v1",),
    )
    parser.add_argument(
        "--visibility-multiline-signature-schema",
        choices=(_VISIBILITY_MULTILINE_SIGNATURE_SCHEMA,),
    )
    args = parser.parse_args()
    try:
        result = compare_files(
            args.candidate,
            args.fixture,
            profile=args.profile,
            def_field_schema=args.def_field_schema,
            ast_field_schema=args.ast_field_schema,
            empty_typed_hash_schema=args.empty_typed_hash_schema,
            empty_typed_array_schema=args.empty_typed_array_schema,
            case_schema=args.case_schema,
            case_control_schema=args.case_control_schema,
            property_schema=args.property_schema,
            nominal_constant_schema=args.nominal_constant_schema,
            tuple_literal_schema=args.tuple_literal_schema,
            generic_value_schema=args.generic_value_schema,
            union_type_schema=args.union_type_schema,
            method_ivar_assignment_schema=args.method_ivar_assignment_schema,
            method_ivar_generic_parameter_schema=args.method_ivar_generic_parameter_schema,
            index_read_schema=args.index_read_schema,
            index_write_schema=args.index_write_schema,
            source_root_require_prefix_schema=args.source_root_require_prefix_schema,
            nominal_if_else_schema=args.nominal_if_else_schema,
            function_control_flow_schema=args.function_control_flow_schema,
            implicit_method_call_block_schema=args.implicit_method_call_block_schema,
            return_while_mode=args.return_while_method,
            nominal_unless_else_schema=args.nominal_unless_else_schema,
            unary_not_schema=args.unary_not_schema,
            loop_transfer_schema=args.loop_transfer_schema,
            floor_division_schema=args.floor_division_schema,
            is_a_predicate_schema=args.is_a_predicate_schema,
            visibility_receiver_method_schema=args.visibility_receiver_method_schema,
            visibility_receiver_class_variable_schema=args.visibility_receiver_class_variable_schema,
            visibility_multiline_signature_schema=args.visibility_multiline_signature_schema,
            block_parameter_schema=args.block_parameter_schema,
            block_ast_schema=args.block_ast_schema,
        )
    except (ProjectionError, KeyError, TypeError) as error:
        print(f"source-span projection failed: {error}")
        return 1
    print(
        "source-span projection passed: "
        f"{result['projected_node_count']} pin nodes; "
        f"{result['candidate_refs_seen']} candidate refs; "
        f"{len(result['derived'])} shorthand-derived assignments"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
