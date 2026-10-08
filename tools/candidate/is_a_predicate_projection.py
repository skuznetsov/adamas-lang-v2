"""Source-authenticated support for the measured IsAPredicate projection.

This module validates only the opt-in comparison profile and the new
payload-free candidate node's source corridor. Expression ownership and type
admission remain the parser's responsibility; the normalizer still performs
whole-root, ref, and ordinary child validation.
"""

from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
from typing import Any, Mapping


SCHEMA = "is-a-predicate-v1"
PROFILE = "is-a-predicate-full-ast-v1"
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
UNION_SCHEMA = "union-type-v1"
NOT_SCHEMA = "unary-not-v1"
RAW_CAPTURE_FIELDS = frozenset({"schema", "profile", "source_sha256", "source", "pin"})

ALL_SELECTORS = frozenset({
    "is_a_predicate_schema", "def_field_schema", "ast_field_schema",
    "union_type_schema", "unary_not_schema", "case_schema", "case_control_schema",
    "property_schema", "nominal_constant_schema", "index_read_schema",
    "visibility_receiver_method_schema", "visibility_receiver_class_variable_schema",
    "shorthand_block_schema", "block_parameter_schema", "block_ast_schema",
    "index_write_schema", "source_root_require_prefix_schema",
    "nominal_if_else_schema", "nominal_unless_else_schema",
    "empty_typed_hash_schema", "empty_typed_array_schema",
    "visibility_multiline_signature_schema", "method_ivar_generic_parameter_schema",
    "method_ivar_assignment_schema", "nominal_if_else_schema",
})

NODE_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
RECEIVER_KINDS = frozenset({"ExpressionsParen", "Var", "Call", "InstanceVariable"})
TYPE_KINDS = frozenset({"Path", "GenericType", "UnionType", "NilableType"})
PIN_NODE_FIELDS = frozenset({
    "id", "kind", "fields", "children", "location", "end_location", "name_location",
})
PIN_EDGE_FIELDS = frozenset({"edge", "node"})
PIN_LOCATION_FIELDS = frozenset({"byte_offset", "column", "filename", "line"})


class IsAPredicateProjectionError(ValueError):
    """The explicit IsA profile or candidate source shape is outside its slice."""


def _fail(message: str) -> None:
    raise IsAPredicateProjectionError(message)


def validate_profile_tuple(
    *,
    profile: str,
    is_a_predicate_schema: str | None,
    def_field_schema: str,
    ast_field_schema: str,
    union_type_schema: str | None,
    unary_not_schema: str | None,
    selectors: Mapping[str, Any] | None = None,
) -> str:
    """Validate the one measured IsA tuple; selectors are never inferred."""
    if profile != PROFILE:
        _fail("IsA projection requires its explicit full-AST profile")
    if (
        is_a_predicate_schema != SCHEMA
        or def_field_schema != DEF_SCHEMA
        or ast_field_schema != AST_SCHEMA
        or union_type_schema != UNION_SCHEMA
        or unary_not_schema != NOT_SCHEMA
    ):
        _fail("IsA projection requires its exact predicate/Def/AST/Union/Not selector tuple")
    provided = dict(selectors or {})
    if set(provided) - ALL_SELECTORS:
        _fail("IsA projection received an unknown selector")
    expected = {
        "is_a_predicate_schema": SCHEMA,
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
        "union_type_schema": UNION_SCHEMA,
        "unary_not_schema": NOT_SCHEMA,
    }
    if any(provided.get(name) != value for name, value in expected.items()):
        _fail("IsA selector map does not match the explicit profile tuple")
    if any(value is not None for name, value in provided.items() if name not in expected):
        _fail("IsA profile does not compose with unrelated selectors")
    return "is-a"


def load_raw_fixture(
    path: str | Path,
    *,
    expected_profile: str,
) -> dict[str, Any]:
    """Load an immutable raw Pin fixture under an explicit IsA comparison override."""
    raw_path = Path(path)
    if expected_profile != PROFILE:
        _fail("IsA raw fixture requires the explicit measured comparison profile")
    try:
        raw = json.loads(raw_path.read_bytes())
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        _fail(f"cannot read raw IsA Pin fixture: {error}")
    if (
        not isinstance(raw, dict)
        or set(raw) != RAW_CAPTURE_FIELDS
        or type(raw.get("schema")) is not int
        or raw.get("schema") != 1
        or raw.get("profile") != "source-span"
    ):
        _fail("IsA fixture must be an exact immutable source-span Pin capture")
    source = raw.get("source")
    source_digest = raw.get("source_sha256")
    pin = raw.get("pin")
    if not isinstance(source, str) or not _is_lower_sha256(source_digest) or not isinstance(pin, dict):
        _fail("IsA raw capture has invalid source or Pin identity fields")
    try:
        source_bytes = source.encode("utf-8")
    except UnicodeEncodeError as error:
        _fail(f"IsA source is not valid UTF-8: {error}")
    if hashlib.sha256(source_bytes).hexdigest() != source_digest:
        _fail("IsA raw capture source SHA-256 mismatch")
    return raw


def _is_lower_sha256(value: Any) -> bool:
    return (
        isinstance(value, str)
        and len(value) == 64
        and all(char in "0123456789abcdef" for char in value)
    )


def _span(source: bytes, node: Any, label: str) -> tuple[int, int]:
    if not isinstance(node, dict):
        _fail(f"{label} is not a candidate node")
    value = node.get("span")
    if (
        not isinstance(value, list)
        or len(value) != 2
        or any(type(part) is not int for part in value)
    ):
        _fail(f"{label} requires an exact half-open source span")
    start, end = value
    if start < 0 or end < start or end > len(source):
        _fail(f"{label} span is outside the source revision")
    return start, end


def _is_identifier_start(codepoint: int) -> bool:
    return (
        0x41 <= codepoint <= 0x5A
        or 0x61 <= codepoint <= 0x7A
        or codepoint == 0x5F
        or codepoint > 0x9F
    )


def _is_identifier_part(codepoint: int) -> bool:
    return _is_identifier_start(codepoint) or 0x30 <= codepoint <= 0x39


class IsAPredicateSourceIndex:
    """Demand-driven byte index for authored receivers and exact ``is_a?`` tokens.

    It skips only complete comments and uncomplicated one-line strings. It
    stops on ambiguous lexical forms so bytes from a macro, escaped/interpolated
    literal, regex, command, or heredoc cannot lend source authority.
    """

    def __init__(self, source: bytes):
        if not isinstance(source, bytes):
            _fail("IsA source index requires immutable source bytes")
        try:
            source.decode("utf-8")
        except UnicodeDecodeError:
            self._valid_utf8 = False
            self._stopped = True
        else:
            self._valid_utf8 = True
            self._stopped = False
        self.source = source
        self._cursor = 0
        self._receivers: set[int] = set()
        self._is_a_tokens: set[int] = set()

    def authored_receiver_start(self, offset: int) -> bool:
        if type(offset) is not int or offset < 0 or offset >= len(self.source):
            return False
        self._index_through(offset)
        return offset in self._receivers

    def authored_is_a_token(self, offset: int) -> bool:
        if type(offset) is not int or offset < 0 or offset >= len(self.source):
            return False
        self._index_through(offset)
        return offset in self._is_a_tokens

    def _index_through(self, offset: int) -> None:
        source = self.source
        while not self._stopped and self._cursor <= offset and self._cursor < len(source):
            byte = source[self._cursor]
            if byte in (0x20, 0x09, 0x0A, 0x3B, 0x2E, 0x29, 0x5B, 0x5D, 0x7D,
                        0x2C, 0x3D, 0x26, 0x7C, 0x21, 0x3F, 0x2B, 0x2D, 0x2A, 0x3E):
                self._cursor += 1
            elif source.startswith(b"::", self._cursor):
                # A constant-path separator belongs to the preceding path,
                # not to a SymbolLiteral. Consume it atomically so later
                # authored expression tokens remain indexable.
                self._cursor += 2
            elif byte == ord(":"):
                next_offset = self._cursor + 1
                if next_offset < len(source):
                    next_codepoint, _width = self._codepoint_at(next_offset)
                    if _is_identifier_start(next_codepoint):
                        # Do not borrow the inner identifier of a no-gap
                        # SymbolLiteral as an independent expression receiver.
                        self._stopped = True
                        continue
                self._cursor += 1
            elif byte == 0x0D:
                if self._cursor + 1 < len(source) and source[self._cursor + 1] == 0x0A:
                    self._cursor += 2
                else:
                    self._stopped = True
            elif byte == ord("#"):
                if source.startswith(b"#<loc:", self._cursor):
                    self._stopped = True
                else:
                    self._skip_comment()
            elif byte == ord('"'):
                self._skip_plain_string()
            elif byte == ord("{"):
                if self._starts(b"{{") or self._starts(b"{%"):
                    self._stopped = True
                else:
                    self._cursor += 1
            elif byte == ord("<") and self._starts(b"<<"):
                self._stopped = True
            elif byte in (ord("%"), ord("/"), ord("'"), ord("\\"), ord("`")):
                self._stopped = True
            elif byte == 0:
                self._stopped = True
            elif byte == ord("$"):
                # Global-variable syntax is not a supported receiver origin
                # for this projection. In particular, do not skip '$' and
                # then authenticate the identifier bytes that follow it.
                self._stopped = True
            elif byte == ord("("):
                self._receivers.add(self._cursor)
                self._cursor += 1
            elif byte == ord("@"):
                self._scan_at_variable()
            elif 0x30 <= byte <= 0x39:
                self._scan_numeric_prefix()
            else:
                codepoint, width = self._codepoint_at(self._cursor)
                if _is_identifier_start(codepoint):
                    self._scan_identifier()
                else:
                    self._cursor += width

    def _scan_numeric_prefix(self) -> None:
        """Keep numeric token interiors from lending identifier authority.

        This mirrors only the existing bounded integer forms needed to move
        past a complete numeric token. A digit-adjacent identifier remains an
        opaque numeric-extension region, while already supported decimal
        ``_u64`` and hexadecimal ``_u8`` literals remain skippable.
        """
        start = self._cursor
        source = self.source

        if source.startswith((b"0x", b"0X"), start):
            cursor = start + 2
            digit_start = cursor
            while cursor < len(source) and self._is_hex_digit(source[cursor]):
                cursor += 1
            if cursor == digit_start or cursor + 3 > len(source) or source[cursor:cursor + 3] != b"_u8":
                self._stopped = True
                return
            digits = source[digit_start:cursor]
            if len(digits) > 2 or int(digits, 16) > 255:
                self._stopped = True
                return
            cursor += 3
            if cursor < len(source):
                codepoint, _width = self._codepoint_at(cursor)
                if _is_identifier_part(codepoint):
                    self._stopped = True
                    return
            self._cursor = cursor
            return

        cursor = start
        while cursor < len(source):
            if source.startswith(b"_u64", cursor):
                body = source[start:cursor]
                if not self._valid_decimal_u64_body(body):
                    self._stopped = True
                    return
                finish = cursor + 4
                if finish < len(source):
                    codepoint, _width = self._codepoint_at(finish)
                    if _is_identifier_part(codepoint):
                        self._stopped = True
                        return
                self._cursor = finish
                return
            if 0x30 <= source[cursor] <= 0x39 or source[cursor] == ord("_"):
                cursor += 1
                continue
            break

        if cursor > start:
            if cursor < len(source):
                codepoint, _width = self._codepoint_at(cursor)
                if _is_identifier_part(codepoint):
                    self._stopped = True
                    return
            self._cursor = cursor
            return

        self._stopped = True

    @staticmethod
    def _is_hex_digit(byte: int) -> bool:
        return 0x30 <= byte <= 0x39 or 0x41 <= byte <= 0x46 or 0x61 <= byte <= 0x66

    @staticmethod
    def _valid_decimal_u64_body(body: bytes) -> bool:
        if not body or (body.startswith(b"0") and len(body) > 1):
            return False
        previous_digit = False
        digits = bytearray()
        for index, byte in enumerate(body):
            if 0x30 <= byte <= 0x39:
                digits.append(byte)
                previous_digit = True
            elif byte == ord("_"):
                if not previous_digit or index + 1 >= len(body) or not 0x30 <= body[index + 1] <= 0x39:
                    return False
                previous_digit = False
            else:
                return False
        return previous_digit and int(digits) <= 18_446_744_073_709_551_615

    def _starts(self, text: bytes) -> bool:
        return self.source.startswith(text, self._cursor)

    def _skip_comment(self) -> None:
        while self._cursor < len(self.source):
            byte = self.source[self._cursor]
            if byte == 0x0A:
                self._cursor += 1
                return
            if byte == 0x0D:
                if self._cursor + 1 < len(self.source) and self.source[self._cursor + 1] == 0x0A:
                    self._cursor += 2
                else:
                    self._stopped = True
                return
            if byte == 0:
                self._stopped = True
                return
            self._cursor += self._width(self._cursor)

    def _skip_plain_string(self) -> None:
        cursor = self._cursor + 1
        while cursor < len(self.source):
            byte = self.source[cursor]
            if byte == ord('"'):
                self._cursor = cursor + 1
                return
            if byte in (0, 0x0A, 0x0D, ord("\\")):
                self._stopped = True
                return
            if byte == ord("#") and cursor + 1 < len(self.source) and self.source[cursor + 1] == ord("{"):
                self._stopped = True
                return
            cursor += self._width(cursor)
        self._stopped = True

    def _scan_at_variable(self) -> None:
        cursor = self._cursor + 1
        class_variable = cursor < len(self.source) and self.source[cursor] == ord("@")
        if class_variable:
            cursor += 1
            if cursor >= len(self.source):
                self._stopped = True
                return
        codepoint, width = self._codepoint_at(cursor)
        if not _is_identifier_start(codepoint):
            self._stopped = True
            return
        if not class_variable:
            self._receivers.add(self._cursor)
        cursor += width
        while cursor < len(self.source):
            codepoint, width = self._codepoint_at(cursor)
            if not _is_identifier_part(codepoint):
                break
            cursor += width
        self._cursor = cursor

    def _scan_identifier(self) -> None:
        start = self._cursor
        codepoint, width = self._codepoint_at(self._cursor)
        self._receivers.add(start)
        self._cursor += width
        while self._cursor < len(self.source):
            codepoint, width = self._codepoint_at(self._cursor)
            if not _is_identifier_part(codepoint):
                break
            self._cursor += width
        if self._cursor < len(self.source) and self.source[self._cursor] in (ord("?"), ord("!")):
            suffix = self.source[self._cursor]
            next_is_eq = self._cursor + 1 < len(self.source) and self.source[self._cursor + 1] == ord("=")
            if not next_is_eq:
                self._cursor += 1
                if suffix == ord("?") and self.source[start:self._cursor] == b"is_a?":
                    if self._cursor >= len(self.source) or not self._suffix_or_identifier_at(self._cursor):
                        self._is_a_tokens.add(start)

    def _suffix_or_identifier_at(self, offset: int) -> bool:
        byte = self.source[offset]
        if byte in (ord("?"), ord("!")):
            return True
        codepoint, _ = self._codepoint_at(offset)
        return _is_identifier_part(codepoint)

    def _codepoint_at(self, offset: int) -> tuple[int, int]:
        first = self.source[offset]
        width = self._width(offset)
        if width == 1:
            return first, 1
        value = first & (0x1F if width == 2 else 0x0F if width == 3 else 0x07)
        for byte in self.source[offset + 1:offset + width]:
            value = (value << 6) | (byte & 0x3F)
        return value, width

    def _width(self, offset: int) -> int:
        first = self.source[offset]
        return 1 if first < 0x80 else 2 if first < 0xE0 else 3 if first < 0xF0 else 4


def _skip_complete_trivia(source: bytes, start: int, end: int) -> int | None:
    """Return the next token after exact whitespace/comments, or refuse."""
    cursor = start
    while cursor < end:
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0A):
            cursor += 1
        elif byte == 0x0D:
            if cursor + 1 >= end or source[cursor + 1] != 0x0A:
                return None
            cursor += 2
        elif byte == ord("#"):
            if source.startswith(b"#<loc:", cursor):
                return None
            while cursor < end and source[cursor] not in (0x0A, 0x0D, 0):
                cursor += _byte_width(source, cursor)
            if cursor < end and source[cursor] == 0x0D:
                if cursor + 1 >= end or source[cursor + 1] != 0x0A:
                    return None
                cursor += 2
            elif cursor < end and source[cursor] == 0x0A:
                cursor += 1
            elif cursor < end:
                return None
        else:
            break
    return cursor


@dataclass(frozen=True, slots=True)
class IsAPredicateShape:
    """Authenticated byte geometry for one candidate IsAPredicate."""

    start: int
    end: int
    receiver: dict[str, Any]
    type_node: dict[str, Any]


def validate_is_a_predicate(
    source: bytes,
    node: dict[str, Any],
    *,
    source_index: IsAPredicateSourceIndex | None = None,
) -> IsAPredicateShape:
    """Validate exact payload-free shape, source ownership, and token layout."""
    if not isinstance(source, bytes):
        _fail("IsA projection requires immutable source bytes")
    if not isinstance(node, dict) or set(node) != NODE_FIELDS or node.get("kind") != "IsAPredicate":
        _fail("IsAPredicate must have exactly its payload-free common fields")
    ref = node.get("ref")
    if type(ref) is not int or ref < 0:
        _fail("IsAPredicate requires an exact nonnegative integer ref")
    if node.get("path_is_absolute") is not False or node.get("is_struct") is not False or node.get("is_abstract") is not False:
        _fail("IsAPredicate has forbidden common metadata")
    children = node.get("children")
    if not isinstance(children, list) or len(children) != 2 or any(not isinstance(child, dict) for child in children):
        _fail("IsAPredicate requires exactly ordered receiver and type children")
    receiver, type_node = children
    if receiver.get("kind") not in RECEIVER_KINDS or type_node.get("kind") not in TYPE_KINDS:
        _fail("IsAPredicate has an unmeasured receiver or type child")
    child_refs = [child.get("ref") for child in children]
    if any(type(child_ref) is not int or child_ref < 0 for child_ref in child_refs) or child_refs[0] == child_refs[1]:
        _fail("IsAPredicate requires distinct ordered child refs")
    start, end = _span(source, node, "IsAPredicate")
    receiver_start, receiver_end = _span(source, receiver, "IsAPredicate receiver")
    type_start, type_end = _span(source, type_node, "IsAPredicate type")
    if not (start == receiver_start < receiver_end < type_start < type_end <= end):
        _fail("IsAPredicate source spans must own receiver before type")
    source_index = source_index or IsAPredicateSourceIndex(source)
    if (
        source_index.source is not source
        or not source_index._valid_utf8
        or not source_index.authored_receiver_start(receiver_start)
    ):
        _fail("IsAPredicate receiver must begin at an authored source token")

    dot = _skip_complete_trivia(source, receiver_end, end)
    if dot is None or dot >= type_start or source[dot:dot + 1] != b".":
        _fail("IsAPredicate must own an authored dot after receiver trivia")
    keyword = _skip_complete_trivia(source, dot + 1, type_start)
    if (
        keyword is None
        or not source_index.authored_is_a_token(keyword)
        or not source.startswith(b"is_a?", keyword)
        or not _token_end(source, keyword + len(b"is_a?"))
    ):
        _fail("IsAPredicate must own the complete authored is_a? token")
    keyword_end = keyword + len(b"is_a?")
    opener = _skip_complete_trivia(source, keyword_end, end)
    if opener is None:
        _fail("IsAPredicate has incomplete trivia before type delimiter")
    if opener < end and source[opener:opener + 1] == b"(":
        close = end - 1
        if (
            close <= opener
            or source[close:close + 1] != b")"
            or _skip_complete_trivia(source, opener + 1, type_start) != type_start
            or _skip_complete_trivia(source, type_end, close) != close
        ):
            _fail("parenthesized IsAPredicate must own exact type delimiters and trivia")
    elif not (
        opener == type_start
        and keyword_end < type_start
        and _horizontal_only(source, keyword_end, type_start)
        and type_end == end
    ):
        _fail("unparenthesized IsAPredicate requires a same-line horizontal type separator")
    _reject_path_prefix_borrow(source, type_node, type_start, type_end)
    return IsAPredicateShape(start, end, receiver, type_node)


def _token_end(source: bytes, offset: int) -> bool:
    if offset >= len(source):
        return True
    byte = source[offset]
    if byte in (ord("?"), ord("!")):
        return False
    codepoint, _width = _codepoint_at(source, offset)
    return not _is_identifier_part(codepoint)


def _horizontal_only(source: bytes, start: int, end: int) -> bool:
    return start < end and all(byte in (0x20, 0x09) for byte in source[start:end])


def _byte_width(source: bytes, offset: int) -> int:
    first = source[offset]
    return 1 if first < 0x80 else 2 if first < 0xE0 else 3 if first < 0xF0 else 4


def _codepoint_at(source: bytes, offset: int) -> tuple[int, int]:
    first = source[offset]
    width = _byte_width(source, offset)
    if width == 1:
        return first, 1
    value = first & (0x1F if width == 2 else 0x0F if width == 3 else 0x07)
    for byte in source[offset + 1:offset + width]:
        value = (value << 6) | (byte & 0x3F)
    return value, width


def _reject_path_prefix_borrow(source: bytes, type_node: dict[str, Any], start: int, end: int) -> None:
    """Do not let a Path child borrow only the prefix of a longer name token."""
    if type_node.get("kind") != "Path" or end >= len(source):
        return
    byte = source[end]
    if byte in (ord("?"), ord("!")):
        _fail("IsAPredicate Path type cannot end before a method-name suffix")
    if byte < 0x80:
        codepoint = byte
    else:
        codepoint, _width = _codepoint_at(source, end)
    if _is_identifier_part(codepoint):
        _fail("IsAPredicate Path type cannot borrow an identifier prefix")


def _validate_pin_location(value: Any, label: str, *, nullable: bool) -> dict[str, Any] | None:
    if value is None and nullable:
        return None
    if not isinstance(value, dict) or set(value) != PIN_LOCATION_FIELDS:
        _fail(f"{label} must be a Pin location object")
    if (
        type(value.get("byte_offset")) is not int
        or value["byte_offset"] < 0
        or type(value.get("line")) is not int
        or value["line"] < 1
        or type(value.get("column")) is not int
        or value["column"] < 1
        or not isinstance(value.get("filename"), str)
        or not value["filename"]
    ):
        _fail(f"{label} has invalid exact location fields")
    return value


def _validate_pin_node_dictionary(node: Any, label: str) -> dict[str, Any]:
    """Check the common Pin node envelope without imposing other node semantics."""
    if not isinstance(node, dict) or set(node) != PIN_NODE_FIELDS:
        _fail(f"{label} must be a complete Pin node dictionary")
    if type(node.get("id")) is not int or node["id"] < 0:
        _fail(f"{label} has an invalid Pin node id")
    if not isinstance(node.get("kind"), str) or not node["kind"]:
        _fail(f"{label} has an invalid Pin node kind")
    if not isinstance(node.get("fields"), dict) or not isinstance(node.get("children"), list):
        _fail(f"{label} has invalid Pin fields or children")
    for field in ("location", "end_location", "name_location"):
        _validate_pin_location(node.get(field), f"{label}.{field}", nullable=True)
    for index, child in enumerate(node["children"]):
        if not isinstance(child, dict) or set(child) != PIN_EDGE_FIELDS:
            _fail(f"{label} child {index} must be an exact Pin edge")
        if not isinstance(child.get("edge"), str) or not child["edge"]:
            _fail(f"{label} child {index} has an invalid edge name")
        nested = child.get("node")
        if not isinstance(nested, dict) or set(nested) != PIN_NODE_FIELDS:
            _fail(f"{label} child {index} must contain a complete Pin node dictionary")
    return node


def _pin_children(node: dict[str, Any], expected_edges: tuple[str, ...], label: str) -> list[dict[str, Any]]:
    children = node.get("children")
    if not isinstance(children, list) or len(children) != len(expected_edges):
        _fail(f"{label} requires exactly {len(expected_edges)} ordered Pin children")
    nodes: list[dict[str, Any]] = []
    for index, (child, expected_edge) in enumerate(zip(children, expected_edges)):
        if not isinstance(child, dict) or set(child) != PIN_EDGE_FIELDS or child.get("edge") != expected_edge:
            _fail(f"{label} child {index} must be the {expected_edge!r} edge")
        nodes.append(_validate_pin_node_dictionary(child.get("node"), f"{label}.{expected_edge}"))
    return nodes


def validate_pin_is_a_node(node: Any) -> None:
    """Validate measured Pin ``Crystal::IsA`` metadata and ordered children.

    This checks the Pin representation only. The caller must first validate
    the explicit IsA profile and separately authenticate candidate ownership.
    """
    pin_node = _validate_pin_node_dictionary(node, "IsA")
    if pin_node["kind"] != "Crystal::IsA":
        _fail("expected a Crystal::IsA Pin node")
    _validate_pin_location(pin_node.get("location"), "Crystal::IsA.location", nullable=False)
    _validate_pin_location(pin_node.get("end_location"), "Crystal::IsA.end_location", nullable=False)
    if pin_node["name_location"] is not None:
        _fail("Crystal::IsA must not carry a name location")
    fields = pin_node["fields"]
    if set(fields) != {"nil_check"} or type(fields.get("nil_check")) is not bool:
        _fail("Crystal::IsA requires exactly one boolean nil_check field")
    obj, const = _pin_children(pin_node, ("obj", "const"), "Crystal::IsA")
    _validate_pin_location(obj.get("location"), "Crystal::IsA.obj.location", nullable=False)
    _validate_pin_location(obj.get("end_location"), "Crystal::IsA.obj.end_location", nullable=False)

    if fields["nil_check"]:
        nil_fields = const["fields"]
        if (
            const["kind"] != "Crystal::Path"
            or set(nil_fields) != {"global", "names", "visibility"}
            or type(nil_fields.get("global")) is not bool
            or nil_fields["global"] is not True
            or nil_fields["names"] != ["Nil"]
            or nil_fields["visibility"] != "Public"
            or const["location"] is not None
            or const["end_location"] is not None
            or const["name_location"] is not None
            or const["children"]
        ):
            _fail("nil_check IsA requires the measured synthetic global Nil Path child")
    else:
        # Ordinary target nodes are authored source nodes; null spans are only
        # valid for the synthetic Nil child above.
        _validate_pin_location(const.get("location"), "Crystal::IsA.const.location", nullable=False)
        _validate_pin_location(const.get("end_location"), "Crystal::IsA.const.end_location", nullable=False)


def validate_pin_is_a_control(node: Any) -> None:
    """Validate only the measured non-ternary If/Unless IsA control shape.

    The check requires a direct ordinary IsA condition and ordered cond/then/else
    edges. It does not authorize parsing or projection of any additional owner.
    """
    control = _validate_pin_node_dictionary(node, "IsA control")
    kind = control["kind"]
    if kind not in {"Crystal::If", "Crystal::Unless"}:
        _fail("expected a measured Crystal::If or Crystal::Unless control")
    fields = control["fields"]
    if kind == "Crystal::If":
        if set(fields) != {"else_location", "ternary"} or type(fields.get("ternary")) is not bool or fields["ternary"]:
            _fail("IsA control If must be the measured non-ternary form")
    elif set(fields) != {"else_location"}:
        _fail("IsA control Unless has unexpected fields")

    parent_start = _validate_pin_location(control.get("location"), "IsA control.location", nullable=False)
    parent_end = _validate_pin_location(control.get("end_location"), "IsA control.end_location", nullable=False)
    else_location = _validate_pin_location(fields.get("else_location"), "IsA control.else_location", nullable=False)
    condition, then_node, else_node = _pin_children(
        control, ("cond", "then", "else"), "IsA control",
    )
    validate_pin_is_a_node(condition)
    if condition["fields"]["nil_check"] is not False:
        _fail("IsA control condition must use the ordinary nil_check=false form")

    positions: list[dict[str, Any]] = []
    for label, child in (("cond", condition), ("then", then_node), ("else", else_node)):
        start = _validate_pin_location(child.get("location"), f"IsA control.{label}.location", nullable=False)
        end = _validate_pin_location(child.get("end_location"), f"IsA control.{label}.end_location", nullable=False)
        if start["filename"] != parent_start["filename"] or end["filename"] != parent_start["filename"]:
            _fail("IsA control children must share the parent source filename")
        positions.extend((start, end))

    if else_location["filename"] != parent_start["filename"]:
        _fail("IsA control else_location must share the parent source filename")
    if not (
        parent_start["byte_offset"] <= positions[0]["byte_offset"]
        <= positions[1]["byte_offset"]
        <= positions[2]["byte_offset"]
        <= positions[3]["byte_offset"]
        < else_location["byte_offset"]
        < positions[4]["byte_offset"]
        <= positions[5]["byte_offset"]
        <= parent_end["byte_offset"]
    ):
        _fail("IsA control else_location must lie between then and else source spans")
