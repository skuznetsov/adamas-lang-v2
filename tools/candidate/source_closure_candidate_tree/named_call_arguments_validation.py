"""Byte-derived ownership checks for parenthesized named call arguments.

This guard lexes source independently of candidate node tags, then reconciles
each source key with one exact node, call child slot, and method-body ancestry.
It validates a narrow transport slice; it is not a Crystal parser or AST proof.
"""
from __future__ import annotations

from collections import defaultdict
import importlib.util
from pathlib import Path
import re
import sys


def _attached_block_validator():
    module_name = "_adamas_candidate_attached_block_named_call_validation"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("attached_block_named_call_validation.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            raise ValueError("the fixed attached-block named-call validator cannot be loaded")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(module_name, None)
            raise
    validate = getattr(module, "validate_attached_block_named_call", None)
    if not callable(validate):
        raise ValueError("the fixed attached-block named-call validator has no entry point")
    return validate


_KEYWORDS = {
    b"abstract", b"alias", b"as", b"asm", b"begin", b"break", b"case",
    b"class", b"def", b"do", b"else", b"elsif", b"end", b"ensure",
    b"enum", b"extend", b"false", b"for", b"fun", b"if", b"in",
    b"include", b"lib", b"macro", b"module", b"next", b"nil", b"of",
    b"out", b"pointerof", b"private", b"protected", b"public", b"rescue",
    b"return", b"select", b"self", b"struct", b"then", b"true", b"type",
    b"typeof", b"unless", b"until", b"when", b"while", b"with", b"yield",
}
_CONTROL_WORDS = {
    b"begin", b"break", b"case", b"def", b"do", b"else", b"elsif",
    b"end", b"ensure", b"for", b"if", b"macro", b"next", b"rescue",
    b"return", b"select", b"then", b"unless", b"until", b"when", b"while",
    b"yield",
}
_ALWAYS_OPENERS = {
    b"begin", b"case", b"class", b"def", b"enum", b"fun", b"lib",
    b"macro", b"module", b"select", b"struct",
}
_OPENERS = _ALWAYS_OPENERS | {b"for", b"if", b"unless", b"until", b"while"}
_OPEN_TO_CLOSE = {b"(": b")", b"[": b"]", b"{": b"}"}
_CLOSE_TO_OPEN = {value: key for key, value in _OPEN_TO_CLOSE.items()}
_PAIRS = (
    b"&&=", b"||=", b"//=", b"<<=", b">>=", b"...", b"::", b"&.",
    b"=>", b"==", b"!=", b">=", b"<=", b"&&", b"||", b"//", b"<<",
    b">>", b"+=", b"-=", b"*=", b"/=", b"%=", b"&=", b"|=", b"^=",
    b"..",
)
_EXPRESSION_ANCESTORS = {
    "Expressions", "ExpressionsParen", "NumberLiteral", "Var", "Call",
    "Assign", "OpAssign", "ClassVariable", "BoolLiteral", "If", "While",
    "StringLiteral", "Require", "InstanceVariable", "ReadInstanceVar",
    "Unless", "Or", "Return", "And", "Ternary", "NilLiteral",
    "NilPredicate", "NilableCast", "Not", "HashLiteral", "ArrayLiteral",
    "IsAPredicate", "CharLiteral", "Break", "Next", "Case", "WhenArm",
    "WhenHeader", "WhenBody", "ElseArm", "NamedArgument",
}
_EXPRESSION_VALUES = {
    "ExpressionsParen", "NumberLiteral", "Var", "Call",
    "Assign", "OpAssign", "ClassVariable", "BoolLiteral", "If", "While",
    "StringLiteral", "Require", "Path", "InstanceVariable", "ReadInstanceVar",
    "Unless", "Or", "Return", "And", "Ternary", "NilLiteral",
    "NilPredicate", "NilableCast", "Not", "HashLiteral", "ArrayLiteral",
    "IsAPredicate", "CharLiteral", "Case", "ProcLiteral", "Break", "Next",
}
_BLOCKED_ANCESTORS = {
    "Block", "CallWithBlock", "Path", "MethodDef", "MethodBody", "NominalBody",
    "ModuleDef", "ClassDef", "ProcLiteralBody",
}
_MISSING = object()


class _Token:
    __slots__ = ("text", "start", "end", "identifier", "unicode", "line_before", "kind")

    def __init__(self, text, start, end, *, identifier=False, unicode=False,
                 line_before=False, kind="punct"):
        self.text = text
        self.start = start
        self.end = end
        self.identifier = identifier
        self.unicode = unicode
        self.line_before = line_before
        self.kind = kind


class _Argument:
    __slots__ = ("start", "end", "key", "key_start", "key_end", "colon_start",
                 "colon_end", "value_start", "value_end")

    def __init__(self, start, end, key=None, key_start=None, key_end=None,
                 colon_start=None, colon_end=None, value_start=None, value_end=None):
        self.start = start
        self.end = end
        self.key = key
        self.key_start = key_start
        self.key_end = key_end
        self.colon_start = colon_start
        self.colon_end = colon_end
        self.value_start = value_start
        self.value_end = value_end


class _Call:
    __slots__ = ("start", "end", "form", "receiver", "name", "name_start",
                 "name_end", "open", "close", "arguments", "trailing_comma")

    def __init__(self, start, end, form, receiver, name, name_start, name_end,
                 opening, closing, arguments, trailing_comma):
        self.start = start
        self.end = end
        self.form = form
        self.receiver = receiver
        self.name = name
        self.name_start = name_start
        self.name_end = name_end
        self.open = opening
        self.close = closing
        self.arguments = arguments
        self.trailing_comma = trailing_comma


class _SourceIndex:
    def __init__(self, source, *, begin_inventory=False):
        if type(source) is not bytes:
            raise ValueError("named-call source must be exact bytes")
        try:
            source.decode("utf-8", "strict")
        except UnicodeDecodeError as exc:
            raise ValueError("named-call source is not valid UTF-8") from exc
        self.source = source
        self.begin_inventory = begin_inventory
        self.tokens = []
        self.matching = {}
        self.interpolation_ranges = []
        self.interpolation_inventory_complete = True
        self.method_ranges = []
        self.calls = []
        self.occurrences = []
        self._expression_start_cache = {}
        self._inline_body_ends = {}
        self._lex()
        self._pair_delimiters()
        self.method_ranges = self._discover_method_bodies()
        self._discover_calls()

    def _lex(self):
        source = self.source
        cursor = 0
        line_before = True
        while cursor < len(source):
            byte = source[cursor]
            if byte in (0x20, 0x09, 0x0c):
                cursor += 1
                continue
            if byte in (0x0a, 0x0d):
                cursor = self._newline_end(cursor)
                line_before = True
                continue
            if byte == 0x23:
                while cursor < len(source) and source[cursor] not in (0x0a, 0x0d):
                    cursor += 1
                continue

            start = cursor
            if byte == 0x22:
                if self.begin_inventory:
                    cursor = self._skip_literal_inventory(cursor, "quoted")
                else:
                    cursor = self._skip_quoted(cursor, byte)
                token = _Token(b"<literal>", start, cursor, line_before=line_before, kind="literal")
            elif byte == 0x27:
                if self.begin_inventory:
                    cursor = self._skip_literal_inventory(cursor, "character")
                else:
                    cursor = self._skip_quoted(cursor, byte, allow_interpolation=False)
                token = _Token(b"<literal>", start, cursor, line_before=line_before, kind="literal")
            elif byte == 0x25 and self._literal_can_start():
                if self.begin_inventory:
                    end = self._skip_literal_inventory(cursor, "percent")
                else:
                    end = self._skip_percent_literal(cursor)
                if end is None:
                    cursor += 1
                    token = _Token(b"%", start, cursor, line_before=line_before)
                else:
                    cursor = end
                    token = _Token(b"<literal>", start, cursor, line_before=line_before, kind="literal")
            elif byte == 0x2f and self._regex_can_start():
                if self.begin_inventory:
                    end = self._skip_literal_inventory(cursor, "regex")
                else:
                    end = self._skip_regex(cursor)
                if end is None:
                    raise ValueError("regex-versus-operator source boundary is ambiguous")
                cursor = end
                token = _Token(b"<literal>", start, cursor, line_before=line_before, kind="literal")
            elif byte in (0x40, 0x24):
                cursor = self._skip_variable(cursor)
                token = _Token(b"<literal>", start, cursor, line_before=line_before, kind="literal")
            elif self._identifier_start(byte):
                cursor = self._skip_identifier(cursor)
                raw = source[start:cursor]
                token = _Token(raw, start, cursor, identifier=True,
                               unicode=any(part >= 0x80 for part in raw),
                               line_before=line_before, kind="identifier")
            elif 0x30 <= byte <= 0x39:
                cursor = self._skip_number(cursor)
                token = _Token(b"<literal>", start, cursor, line_before=line_before, kind="literal")
            else:
                pair = next((item for item in _PAIRS if source.startswith(item, cursor)), None)
                if pair is not None:
                    cursor += len(pair)
                    token = _Token(pair, start, cursor, line_before=line_before)
                else:
                    cursor += self._utf8_width(byte)
                    token = _Token(source[start:cursor], start, cursor,
                                   unicode=byte >= 0x80, line_before=line_before)
            self.tokens.append(token)
            if len(self.tokens) > len(source):
                raise ValueError("named-call token count exceeds the source-byte bound")
            line_before = False

    def _newline_end(self, cursor):
        if self.source[cursor] == 0x0d and cursor + 1 < len(self.source) and self.source[cursor + 1] == 0x0a:
            return cursor + 2
        return cursor + 1

    @staticmethod
    def _utf8_width(byte):
        if byte < 0x80:
            return 1
        if byte < 0xE0:
            return 2
        if byte < 0xF0:
            return 3
        return 4

    @staticmethod
    def _identifier_start(byte):
        return byte == 0x5F or 0x41 <= byte <= 0x5A or 0x61 <= byte <= 0x7A or byte >= 0x80

    @staticmethod
    def _identifier_continue(byte):
        return _SourceIndex._identifier_start(byte) or 0x30 <= byte <= 0x39

    def _skip_identifier(self, cursor):
        cursor += self._utf8_width(self.source[cursor])
        while cursor < len(self.source) and self._identifier_continue(self.source[cursor]):
            cursor += self._utf8_width(self.source[cursor])
        if cursor < len(self.source) and self.source[cursor] in (0x3f, 0x21):
            if self.source[cursor] != 0x21 or cursor + 1 >= len(self.source) or self.source[cursor + 1] != 0x3d:
                cursor += 1
        return cursor


    def _skip_number(self, cursor):
        source = self.source
        start = cursor
        if source.startswith((b"0x", b"0X", b"0o", b"0O", b"0b", b"0B"), cursor):
            cursor += 2
            while cursor < len(source) and (self._identifier_continue(source[cursor]) or source[cursor] == 0x5f):
                cursor += self._utf8_width(source[cursor])
            return cursor
        while cursor < len(source) and (0x30 <= source[cursor] <= 0x39 or source[cursor] == 0x5f):
            cursor += 1
        if (cursor + 1 < len(source) and source[cursor] == 0x2e and
                0x30 <= source[cursor + 1] <= 0x39 and not source.startswith(b"..", cursor)):
            cursor += 1
            while cursor < len(source) and (0x30 <= source[cursor] <= 0x39 or source[cursor] == 0x5f):
                cursor += 1
        if cursor < len(source) and source[cursor] in b"eE":
            exponent = cursor + 1
            if exponent < len(source) and source[exponent] in b"+-":
                exponent += 1
            digits = exponent
            while exponent < len(source) and (0x30 <= source[exponent] <= 0x39 or source[exponent] == 0x5f):
                exponent += 1
            if exponent > digits:
                cursor = exponent
        if cursor < len(source) and source[cursor] == 0x5f:
            cursor += 1
            while cursor < len(source) and self._identifier_continue(source[cursor]):
                cursor += self._utf8_width(source[cursor])
        elif cursor < len(source) and source[cursor] in b"fF" and cursor + 1 < len(source) and 0x30 <= source[cursor + 1] <= 0x39:
            cursor += 1
            while cursor < len(source) and 0x30 <= source[cursor] <= 0x39:
                cursor += 1
        if cursor == start:
            raise ValueError("numeric source token did not advance")
        return cursor

    def _skip_variable(self, cursor):
        source = self.source
        if source[cursor] == 0x40 and cursor + 1 < len(source) and source[cursor + 1] == 0x40:
            cursor += 2
        else:
            cursor += 1
        if cursor < len(source) and self._identifier_start(source[cursor]):
            return self._skip_identifier(cursor)
        if cursor < len(source) and source[cursor] == 0x2a:
            return cursor + 1
        return cursor

    def _skip_quoted(self, start, quote, *, allow_interpolation=True):
        source = self.source
        triple = quote == 0x22 and source.startswith(bytes((quote, quote, quote)), start)
        frames = [["string", quote, triple, 0, allow_interpolation, None]]
        cursor = start + (3 if triple else 1)
        while cursor < len(source) and frames:
            mode, delimiter, is_triple, _, interpolation, *_ = frames[-1]
            byte = source[cursor]
            if mode == "string":
                if byte == 0x5c:
                    cursor += 2
                    continue
                if interpolation and delimiter == 0x22 and source.startswith(b"#{", cursor):
                    frames.append(["code", 0, False, 1, False, cursor + 2])
                    cursor += 2
                    continue
                close = bytes((delimiter,)) * (3 if is_triple else 1)
                if source.startswith(close, cursor):
                    cursor += len(close)
                    frames.pop()
                    continue
                cursor += self._utf8_width(byte)
                continue
            if byte == 0x23:
                while cursor < len(source) and source[cursor] not in (0x0a, 0x0d):
                    cursor += 1
                continue
            if byte == 0x25 and self._code_literal_can_start(cursor, frames[-1][5]):
                if self.begin_inventory and self._percent_literal_has_interpolation(cursor):
                    raise ValueError(
                        "Begin source interpolation inventory is incomplete for an interpolating percent literal"
                    )
                literal = self._skip_percent_literal_details(cursor)
                if literal is not None:
                    finish, interpolated = literal
                    if interpolated and self._has_interpolation_marker(cursor, finish):
                        # The bounded inventory does not recurse into percent
                        # literal interpolation. Skip its delimiter correctly,
                        # then fail closed rather than miss a nested keyword.
                        self.interpolation_inventory_complete = False
                    cursor = finish
                    continue
            if (byte == 0x2f and not source.startswith(b"//", cursor)
                    and self._code_literal_can_start(cursor, frames[-1][5])):
                if self.begin_inventory and self._regex_has_interpolation(cursor):
                    raise ValueError(
                        "Begin source interpolation inventory is incomplete for an interpolating regex literal"
                    )
                finish = self._skip_regex(cursor)
                if finish is not None:
                    if self._has_interpolation_marker(cursor, finish):
                        self.interpolation_inventory_complete = False
                    cursor = finish
                    continue
            if byte in (0x22, 0x27):
                nested_triple = byte == 0x22 and source.startswith(b'"""', cursor)
                frames.append(["string", byte, nested_triple, 0, byte == 0x22, None])
                cursor += 3 if nested_triple else 1
                continue
            if byte == 0x7b:
                frames[-1][3] += 1
            elif byte == 0x7d:
                frames[-1][3] -= 1
                if frames[-1][3] == 0:
                    self.interpolation_ranges.append((frames[-1][5], cursor))
                    frames.pop()
            elif byte == 0x5c:
                cursor += 2
                continue
            cursor += self._utf8_width(byte)
        if frames:
            raise ValueError("unterminated quoted source literal")
        return cursor

    def _skip_literal_inventory(self, start, literal_kind):
        """Skip a literal while collecting every nested interpolation code range.

        This scanner is used only by the Begin inventory index. It mirrors the
        frontend's iterative literal-frame walk and leaves the ordinary
        named-call token stream unchanged.
        """
        source = self.source
        if literal_kind in ("quoted", "character"):
            quote = 0x22 if literal_kind == "quoted" else 0x27
            triple = quote == 0x22 and source.startswith(b'"""', start)
            frames = [{
                "kind": "string", "opener": quote, "closer": quote,
                "paired": False, "triple": triple, "depth": 0,
                "interpolation_start": -1, "last_can_end": False,
                "interpolates": quote == 0x22,
            }]
            cursor = start + (3 if triple else 1)
        elif literal_kind == "percent":
            opening = self._percent_literal_opening(start)
            if opening is None:
                return None
            cursor, opener, closer, paired, interpolates = opening
            frames = [{
                "kind": "percent", "opener": opener, "closer": closer,
                "paired": paired, "triple": False, "depth": 1,
                "interpolation_start": -1, "last_can_end": False,
                "interpolates": interpolates,
            }]
        elif literal_kind == "regex":
            frames = [{
                "kind": "regex", "opener": 0x2f, "closer": 0x2f,
                "paired": False, "triple": False, "depth": 0,
                "interpolation_start": -1, "last_can_end": False,
                "interpolates": True,
            }]
            cursor = start + 1
        else:
            raise ValueError("unknown source literal inventory frame")

        def close_literal():
            if frames and frames[-1]["kind"] == "code":
                frames[-1]["last_can_end"] = True

        def push_code(interpolation_start):
            frames.append({
                "kind": "code", "opener": 0, "closer": 0,
                "paired": False, "triple": False, "depth": 1,
                "interpolation_start": interpolation_start,
                "last_can_end": False, "interpolates": False,
            })

        def push_string(quote, at):
            triple_quote = quote == 0x22 and source.startswith(b'"""', at)
            frames.append({
                "kind": "string", "opener": quote, "closer": quote,
                "paired": False, "triple": triple_quote, "depth": 0,
                "interpolation_start": -1, "last_can_end": False,
                "interpolates": quote == 0x22,
            })
            return at + (3 if triple_quote else 1)

        while cursor < len(source) and frames:
            frame = frames[-1]
            kind = frame["kind"]
            byte = source[cursor]

            if kind == "string":
                if byte == 0x5c:
                    cursor += 1
                    if cursor < len(source):
                        cursor += self._utf8_width(source[cursor])
                elif frame["triple"] and source.startswith(b'"""', cursor):
                    cursor += 3
                    frames.pop()
                    close_literal()
                elif not frame["triple"] and byte == frame["closer"]:
                    cursor += 1
                    frames.pop()
                    close_literal()
                elif (frame["interpolates"] and byte == 0x23
                      and source.startswith(b"#{", cursor)):
                    push_code(cursor + 2)
                    cursor += 2
                else:
                    cursor += self._utf8_width(byte)
                continue

            if kind == "percent":
                if byte == 0x5c:
                    cursor += 1
                    if cursor < len(source):
                        cursor += self._utf8_width(source[cursor])
                elif (frame["interpolates"] and byte == 0x23
                      and source.startswith(b"#{", cursor)):
                    push_code(cursor + 2)
                    cursor += 2
                elif frame["paired"] and byte == frame["opener"]:
                    frame["depth"] += 1
                    cursor += 1
                elif byte == frame["closer"]:
                    frame["depth"] -= 1
                    cursor += 1
                    if frame["depth"] == 0:
                        frames.pop()
                        close_literal()
                        while cursor < len(source) and self._identifier_continue(source[cursor]):
                            cursor += self._utf8_width(source[cursor])
                else:
                    cursor += self._utf8_width(byte)
                continue

            if kind == "regex":
                if byte == 0x5c:
                    cursor += 1
                    if cursor < len(source):
                        cursor += self._utf8_width(source[cursor])
                # Crystal's lexer recognizes interpolation markers whenever
                # regex escapes are enabled, including inside a character class.
                elif (byte == 0x23 and source.startswith(b"#{", cursor)):
                    push_code(cursor + 2)
                    cursor += 2
                elif byte == 0x5b:
                    frame["paired"] = True
                    cursor += 1
                elif byte == 0x5d:
                    frame["paired"] = False
                    cursor += 1
                elif not frame["paired"] and byte == 0x2f:
                    cursor += 1
                    while cursor < len(source) and source[cursor] in b"imx":
                        cursor += 1
                    frames.pop()
                    close_literal()
                elif byte in (0x0a, 0x0d):
                    raise ValueError("Begin source regex interpolation inventory is incomplete")
                else:
                    cursor += self._utf8_width(byte)
                continue

            if byte in (0x20, 0x09, 0x0c, 0x0a, 0x0d):
                cursor = self._newline_end(cursor) if byte in (0x0a, 0x0d) else cursor + 1
            elif byte == 0x23:
                while cursor < len(source) and source[cursor] not in (0x0a, 0x0d):
                    cursor += self._utf8_width(source[cursor])
            elif byte in (0x22, 0x27):
                cursor = push_string(byte, cursor)
            elif byte == 0x25 and not frame["last_can_end"]:
                opening = self._percent_literal_opening(cursor)
                if opening is None:
                    cursor += 1
                    frame["last_can_end"] = False
                else:
                    content_start, opener, closer, paired, interpolates = opening
                    frames.append({
                        "kind": "percent", "opener": opener, "closer": closer,
                        "paired": paired, "triple": False, "depth": 1,
                        "interpolation_start": -1, "last_can_end": False,
                        "interpolates": interpolates,
                    })
                    cursor = content_start
            elif (byte == 0x2f and not source.startswith(b"//", cursor)
                  and not frame["last_can_end"]):
                frames.append({
                    "kind": "regex", "opener": 0x2f, "closer": 0x2f,
                    "paired": False, "triple": False, "depth": 0,
                    "interpolation_start": -1, "last_can_end": False,
                    "interpolates": True,
                })
                cursor += 1
            elif byte in (0x40, 0x24):
                cursor = self._skip_variable(cursor)
                frame["last_can_end"] = True
            elif self._identifier_start(byte):
                token_start = cursor
                cursor = self._skip_identifier(cursor)
                word = source[token_start:cursor]
                frame["last_can_end"] = word not in _KEYWORDS
            elif 0x30 <= byte <= 0x39:
                cursor = self._skip_number(cursor)
                frame["last_can_end"] = True
            elif byte == 0x7b:
                frame["depth"] += 1
                frame["last_can_end"] = False
                cursor += 1
            elif byte == 0x7d:
                frame["depth"] -= 1
                cursor += 1
                if frame["depth"] <= 0:
                    self.interpolation_ranges.append((frame["interpolation_start"], cursor - 1))
                    frames.pop()
                    close_literal()
                else:
                    frame["last_can_end"] = True
            else:
                pair = next((item for item in _PAIRS if source.startswith(item, cursor)), None)
                if pair is not None:
                    cursor += len(pair)
                    frame["last_can_end"] = pair in (b")", b"]", b"}")
                else:
                    frame["last_can_end"] = byte in (0x29, 0x5d)
                    cursor += self._utf8_width(byte)

        if frames:
            raise ValueError("Begin source interpolation inventory has an incomplete literal boundary")
        return cursor

    def _percent_literal_opening(self, start):
        source = self.source
        cursor = start + 1
        literal_type = None
        if cursor < len(source) and source[cursor] in b"qQwWiIrxs":
            literal_type = source[cursor]
            cursor += 1
        if cursor >= len(source):
            return None
        opener = source[cursor]
        if (opener in (0x20, 0x09, 0x0a, 0x0d) or opener >= 0x80
                or chr(opener).isalnum() or opener == 0x5f):
            return None
        closer = {0x28: 0x29, 0x5b: 0x5d, 0x7b: 0x7d, 0x3c: 0x3e}.get(opener, opener)
        interpolates = literal_type is None or literal_type in b"QWirx"
        return cursor + 1, opener, closer, closer != opener, interpolates

    def _literal_can_start(self):
        if not self.tokens:
            return True
        previous = self.tokens[-1]
        return not (previous.kind == "literal" or
                    previous.identifier and previous.text not in _KEYWORDS or
                    previous.text in (b")", b"]", b"}"))

    def _skip_percent_literal(self, start):
        details = self._skip_percent_literal_details(start)
        return details[0] if details is not None else None

    def _percent_literal_has_interpolation(self, start):
        """Find an interpolation opener without entering unsupported embedded code."""
        source = self.source
        cursor = start + 1
        literal_type = None
        if cursor < len(source) and source[cursor] in b"qQwWiIrxs":
            literal_type = source[cursor]
            cursor += 1
        if cursor >= len(source):
            return False
        opener = source[cursor]
        if opener in (0x20, 0x09, 0x0a, 0x0d) or opener >= 0x80 or chr(opener).isalnum() or opener == 0x5f:
            return False
        interpolating = literal_type is None or literal_type in b"QWirx"
        if not interpolating:
            return False
        close = {0x28: 0x29, 0x5b: 0x5d, 0x7b: 0x7d, 0x3c: 0x3e}.get(opener, opener)
        paired = close != opener
        cursor += 1
        depth = 1
        while cursor < len(source):
            byte = source[cursor]
            if byte == 0x5c:
                cursor += 2
                continue
            if source.startswith(b"#{", cursor):
                return True
            if paired and byte == opener:
                depth += 1
            elif byte == close:
                depth -= 1
                if depth == 0:
                    return False
            cursor += self._utf8_width(byte)
        raise ValueError("unterminated percent source literal")

    def _regex_has_interpolation(self, start):
        """Find an interpolation opener before the regex's unescaped closing slash."""
        source = self.source
        cursor = start + 1
        in_class = False
        while cursor < len(source) and source[cursor] not in (0x0a, 0x0d):
            byte = source[cursor]
            if byte == 0x5c:
                cursor += 2
                continue
            if source.startswith(b"#{", cursor):
                return True
            if byte == 0x5b:
                in_class = True
            elif byte == 0x5d:
                in_class = False
            elif byte == 0x2f and not in_class:
                return False
            cursor += self._utf8_width(byte)
        return False

    def _skip_percent_literal_details(self, start):
        source = self.source
        cursor = start + 1
        literal_type = None
        if cursor < len(source) and source[cursor] in b"qQwWiIrxs":
            literal_type = source[cursor]
            cursor += 1
        if cursor >= len(source):
            return None
        opener = source[cursor]
        if opener in (0x20, 0x09, 0x0a, 0x0d) or opener >= 0x80 or chr(opener).isalnum() or opener == 0x5f:
            return None
        close = {0x28: 0x29, 0x5b: 0x5d, 0x7b: 0x7d, 0x3c: 0x3e}.get(opener, opener)
        paired = close != opener
        cursor += 1
        depth = 1
        while cursor < len(source):
            byte = source[cursor]
            if byte == 0x5c:
                cursor += 2
                continue
            if paired and byte == opener:
                depth += 1
            elif byte == close:
                depth -= 1
                cursor += 1
                if depth == 0:
                    while cursor < len(source) and self._identifier_continue(source[cursor]):
                        cursor += self._utf8_width(source[cursor])
                    interpolated = literal_type is None or literal_type in b"QWirx"
                    return cursor, interpolated
                continue
            cursor += self._utf8_width(byte)
        raise ValueError("unterminated percent source literal")

    def _code_literal_can_start(self, cursor, code_start):
        """Conservatively distinguish interpolation literals from infix operators."""
        source = self.source
        probe = cursor - 1
        lower_bound = max(0, code_start)
        while probe >= lower_bound:
            byte = source[probe]
            if byte in (0x20, 0x09, 0x0c, 0x0a, 0x0d):
                probe -= 1
                continue
            if byte == 0x23:
                while probe >= lower_bound and source[probe] not in (0x0a, 0x0d):
                    probe -= 1
                continue
            break
        if probe < lower_bound:
            return True
        byte = source[probe]
        if byte in b"([{,;:=!?&|+-*%^<>\\\\":
            return True
        if byte in b")]}'\"":
            return False
        if self._identifier_continue(byte):
            end = probe + 1
            while probe >= lower_bound and self._identifier_continue(source[probe]):
                probe -= 1
            word = source[probe + 1:end]
            return word in {
                b"return", b"yield", b"if", b"unless", b"while", b"until",
                b"when", b"in", b"of", b"then", b"else", b"elsif",
            }
        if 0x30 <= byte <= 0x39:
            return False
        return False

    def _has_interpolation_marker(self, start, finish):
        """Detect an unescaped `#{` inside a skipped interpolating literal."""
        source = self.source
        cursor = start + 1
        escaped = False
        while cursor + 1 < finish:
            byte = source[cursor]
            if escaped:
                escaped = False
            elif byte == 0x5c:
                escaped = True
            elif byte == 0x23 and source[cursor + 1] == 0x7b:
                return True
            cursor += 1
        return False

    def _regex_can_start(self):
        if not self.tokens:
            return True
        previous = self.tokens[-1]
        if previous.kind == "literal" or previous.identifier and previous.text not in _KEYWORDS:
            return False
        return previous.text not in (b")", b"]", b"}")

    def _skip_regex(self, start):
        source = self.source
        cursor = start + 1
        in_class = False
        while cursor < len(source) and source[cursor] not in (0x0a, 0x0d):
            byte = source[cursor]
            if byte == 0x5c:
                cursor += 2
                continue
            if byte == 0x5b:
                in_class = True
            elif byte == 0x5d:
                in_class = False
            elif byte == 0x2f and not in_class:
                cursor += 1
                while cursor < len(source) and self._identifier_continue(source[cursor]):
                    cursor += self._utf8_width(source[cursor])
                return cursor
            cursor += self._utf8_width(byte)
        return None

    def _pair_delimiters(self):
        stack = []
        for index, token in enumerate(self.tokens):
            if token.text in _OPEN_TO_CLOSE:
                stack.append((token.text, index))
            elif token.text in _CLOSE_TO_OPEN:
                if not stack or stack[-1][0] != _CLOSE_TO_OPEN[token.text]:
                    raise ValueError("named-call source has ambiguous delimiter ownership")
                _, opening = stack.pop()
                self.matching[opening] = index
                self.matching[index] = opening
        if stack:
            raise ValueError("named-call source has an unmatched delimiter")

    def _member_token(self, index):
        return index > 0 and self.tokens[index - 1].text in (b".", b"&.", b"::")

    def _method_body_start(self, def_index):
        depth = 0
        cursor = def_index + 1
        while cursor < len(self.tokens):
            token = self.tokens[cursor]
            if depth == 0 and token.line_before:
                return cursor
            if depth == 0 and token.text == b";":
                return cursor + 1
            if depth == 0 and token.text == b"end" and not self._member_token(cursor):
                inline_start = self._inline_typed_method_body_start(def_index, cursor)
                if inline_start is None or inline_start in self._inline_body_ends:
                    return None
                self._inline_body_ends[inline_start] = cursor
                return inline_start
            if token.text in _OPEN_TO_CLOSE:
                depth += 1
            elif token.text in _CLOSE_TO_OPEN and depth:
                depth -= 1
            elif depth == 0 and token.text == b"=":
                return None
            cursor += 1
        return None

    def _inline_typed_method_body_start(self, def_index, closer_index):
        """Recognize only the closed same-line typed method shell."""
        name_index = def_index + 1
        if name_index >= closer_index:
            return None
        name = self.tokens[name_index]
        if (name.line_before or not name.identifier or name.unicode or name.text in _KEYWORDS
                or re.fullmatch(rb"[A-Za-z_][A-Za-z0-9_]*", name.text) is None):
            return None

        cursor = name_index + 1
        if cursor < closer_index and self.tokens[cursor].text == b"(":
            opening = self.tokens[cursor]
            closing_index = self.matching.get(cursor)
            if (opening.line_before or closing_index is None
                    or closing_index >= closer_index):
                return None
            if any(self.tokens[index].line_before for index in range(cursor, closing_index + 1)):
                return None
            cursor = closing_index + 1

        if cursor >= closer_index or self.tokens[cursor].text != b":" or self.tokens[cursor].line_before:
            return None
        cursor += 1
        if cursor >= closer_index or self.tokens[cursor].line_before:
            return None

        segment = self.tokens[cursor]
        if (not segment.identifier or segment.unicode
                or re.fullmatch(rb"[A-Z][A-Za-z0-9_]*", segment.text) is None):
            return None
        path_end = segment.end
        cursor += 1
        while cursor < closer_index and self.tokens[cursor].text == b"::":
            separator = self.tokens[cursor]
            cursor += 1
            if (cursor >= closer_index or path_end != separator.start
                    or separator.end != self.tokens[cursor].start):
                return None
            segment = self.tokens[cursor]
            if (not segment.identifier or segment.unicode
                    or re.fullmatch(rb"[A-Z][A-Za-z0-9_]*", segment.text) is None):
                return None
            path_end = segment.end
            cursor += 1

        if cursor > closer_index:
            return None
        body_token = self.tokens[cursor]
        if body_token.line_before:
            return None
        gap = self.source[path_end:body_token.start]
        if not gap or any(byte not in (0x20, 0x09, 0x0c) for byte in gap):
            return None
        if body_token.text == b"end":
            if cursor != closer_index or self._member_token(cursor):
                return None
            return cursor
        body_identifier = body_token.identifier and body_token.text not in _KEYWORDS
        body_literal = body_token.kind == "literal" or body_token.text in (b"true", b"false", b"nil")
        if not (body_identifier or body_literal or body_token.text == b"!"):
            return None

        # The bounded inline form has one standalone closer and no top-level
        # block scope. Balanced subexpressions are skipped as single regions.
        scan = cursor
        while scan < closer_index:
            token = self.tokens[scan]
            if token.line_before or token.text == b";":
                return None
            if token.text in _OPEN_TO_CLOSE:
                nested_close = self.matching.get(scan)
                if nested_close is None or nested_close >= closer_index:
                    return None
                scan = nested_close + 1
                continue
            if token.text in _OPENERS or token.text == b"do":
                return None
            if token.text == b"end" and not self._member_token(scan):
                return None
            scan += 1
        if (closer_index >= len(self.tokens)
                or self.tokens[closer_index].text != b"end"
                or self.tokens[closer_index].line_before
                or self._member_token(closer_index)):
            return None
        return cursor

    def _control_opener(self, index):
        if index == 0:
            return True
        previous = self.tokens[index - 1]
        if self.tokens[index].line_before or previous.text in (
                b";", b"then", b"else", b"elsif", b"begin", b"do", b"(", b"[",
                b"{", b",", b"=", b"=>", b"return", b"yield", b"&&", b"||", b"?"):
            return True
        if self.tokens[index].text in (b"if", b"unless") and previous.text in (
                b"break", b"next", b"true", b"false", b"nil", b"self"):
            return False
        return not self._token_can_end_expression(previous)

    def _method_body_end(self, body_start):
        scopes = [b"def"]
        cursor = body_start
        while cursor < len(self.tokens):
            token = self.tokens[cursor]
            if not self._member_token(cursor):
                if token.text == b"end":
                    scopes.pop()
                    if not scopes:
                        return cursor
                elif token.text == b"do" or token.text in _ALWAYS_OPENERS or (
                        token.text in _OPENERS and self._control_opener(cursor)):
                    scopes.append(token.text)
            cursor += 1
        return None

    def _discover_method_bodies(self):
        ranges = []
        for index, token in enumerate(self.tokens):
            if token.text != b"def" or self._member_token(index):
                continue
            if index and self.tokens[index - 1].text == b"abstract":
                continue
            body_start = self._method_body_start(index)
            if body_start is None:
                raise ValueError("named-call method body boundary is ambiguous")
            end_index = self._method_body_end(body_start)
            if end_index is None:
                raise ValueError("named-call method body boundary is ambiguous")
            expected_inline_end = self._inline_body_ends.pop(body_start, None)
            if expected_inline_end is not None and end_index != expected_inline_end:
                raise ValueError("named-call inline method closer is ambiguous")
            if body_start < end_index:
                ranges.append((self.tokens[body_start].start, self.tokens[end_index].start))
        return ranges

    def _inside_method_body(self, byte):
        return any(start <= byte < end for start, end in self.method_ranges)

    @staticmethod
    def _token_can_end_expression(token):
        return token.kind == "literal" or token.text in (b")", b"]", b"}") or (
            token.identifier and token.text not in _KEYWORDS
        )

    def _call_name(self, open_index):
        index = open_index - 1
        if index < 0 or not self.tokens[index].identifier:
            return None
        if index and self.tokens[index - 1].text == b"::":
            return None
        if index and self.tokens[index - 1].text in (b".", b"&."):
            return index, self.tokens[index].unicode
        if self.tokens[index].text in _CONTROL_WORDS:
            return None
        return index, self.tokens[index].unicode

    def _expression_start(self, index):
        if index < 0 or index >= len(self.tokens):
            return None
        cached = self._expression_start_cache.get(index, _MISSING)
        if cached is not _MISSING:
            return cached
        cursor = index
        visited = []
        while True:
            cached = self._expression_start_cache.get(cursor, _MISSING)
            if cached is not _MISSING:
                result = cached
                break
            visited.append(cursor)
            token = self.tokens[cursor]
            if token.text in _CLOSE_TO_OPEN:
                opening = self.matching.get(cursor)
                if opening is None:
                    result = None
                    break
                if token.text == b")" and opening > 0 and self.tokens[opening - 1].identifier:
                    cursor = opening - 1
                elif token.text == b"]" and opening > 0 and self._atom_or_close(self.tokens[opening - 1]):
                    cursor = opening - 1
                else:
                    cursor = opening
            elif token.text in (b",", b";", b"=", b"=>", b"+", b"-", b"*", b"/", b"//", b"&&", b"||"):
                result = None
                break
            elif not (token.identifier or token.kind == "literal" or token.text in (b"!", b"?")):
                result = None
                break
            if cursor >= 2 and self.tokens[cursor - 1].text in (b".", b"&.", b"::"):
                cursor -= 2
                if cursor < 0:
                    result = None
                    break
                continue
            result = cursor
            break
        for visited_index in visited:
            self._expression_start_cache[visited_index] = result
        return result

    @staticmethod
    def _atom_or_close(token):
        return token.identifier or token.kind == "literal" or token.text in (b")", b"]", b"}")

    def _argument_segments(self, opening, closing):
        if opening + 1 == closing:
            return [], False
        segments = []
        segment_start = opening + 1
        cursor = segment_start
        trailing = False
        while cursor < closing:
            token = self.tokens[cursor]
            if token.text in _OPEN_TO_CLOSE:
                nested_close = self.matching.get(cursor)
                if nested_close is None or nested_close >= closing:
                    raise ValueError("named-call argument delimiter ownership is ambiguous")
                cursor = nested_close + 1
                continue
            if token.text == b",":
                if segment_start == cursor:
                    raise ValueError("named-call argument list has an empty segment")
                segments.append((segment_start, cursor))
                segment_start = cursor + 1
                trailing = segment_start == closing
            cursor += 1
        if segment_start < closing:
            segments.append((segment_start, closing))
            trailing = False
        elif segment_start == closing and not trailing and segments:
            raise ValueError("named-call argument list has ambiguous trailing delimiter")
        if not segments and trailing:
            raise ValueError("named-call argument list contains only a comma")
        return segments, trailing

    def _named_argument(self, segment_start, segment_end):
        if segment_start >= segment_end:
            return None
        key = self.tokens[segment_start]
        if not key.identifier or segment_start + 1 >= segment_end:
            return None
        colon = self.tokens[segment_start + 1]
        if colon.text != b":":
            return None
        if key.unicode:
            raise ValueError("Unicode named keys are outside this source guard's admission claim")
        if not (0x61 <= key.text[0] <= 0x7A or key.text[0] == 0x5F):
            raise ValueError("named-call key spelling is outside the admitted identifier form")
        if segment_start + 2 >= segment_end:
            raise ValueError("named call argument has no value expression")
        value_start = self.tokens[segment_start + 2].start
        value_end = self.tokens[segment_end - 1].end
        if value_start >= value_end:
            raise ValueError("named call argument value span is empty")
        return _Argument(
            key.start, self.tokens[segment_end - 1].end, key=key.text.decode("ascii"),
            key_start=key.start, key_end=key.end, colon_start=colon.start,
            colon_end=colon.end, value_start=value_start, value_end=value_end,
        )

    def _discover_calls(self):
        for opening, token in enumerate(self.tokens):
            if token.text != b"(" or not self._inside_method_body(token.start):
                continue
            closing = self.matching.get(opening)
            name_parts = self._call_name(opening)
            if closing is None or name_parts is None:
                continue
            name_index, unicode_name = name_parts
            receiver = None
            form = "ParenthesizedDirect"
            call_start = self.tokens[name_index].start
            dot = name_index - 1
            if dot >= 0 and self.tokens[dot].text in (b".", b"&."):
                receiver_start_index = self._expression_start(dot - 1)
                if receiver_start_index is None:
                    raise ValueError("receiver call expression boundary is ambiguous")
                receiver = (self.tokens[receiver_start_index].start, self.tokens[dot - 1].end)
                call_start = receiver[0]
                form = "ReceiverParenthesized"

            segments, trailing = self._argument_segments(opening, closing)
            arguments = []
            for arg_start, arg_end in segments:
                first = self.tokens[arg_start]
                last = self.tokens[arg_end - 1]
                named = self._named_argument(arg_start, arg_end)
                arguments.append(named if named is not None else _Argument(first.start, last.end))
            named_arguments = [argument for argument in arguments if argument.key is not None]
            if not named_arguments:
                continue
            if unicode_name:
                raise ValueError("Unicode method names are outside this source guard's admission claim")
            names = set()
            named_indices = [index for index, arg in enumerate(arguments) if arg.key is not None]
            first_named = named_indices[0]
            for order, argument_index in enumerate(named_indices):
                argument = arguments[argument_index]
                if argument.key in names or argument_index != first_named + order:
                    raise ValueError("named call arguments must be unique and a contiguous final suffix")
                names.add(argument.key)
            if first_named + len(named_arguments) != len(arguments):
                raise ValueError("positional call argument follows a named argument")

            name_start = self.tokens[name_index].start
            name_end = self.tokens[name_index].end
            call = _Call(
                call_start, self.tokens[closing].end, form, receiver,
                self.source[name_start:name_end].decode("ascii"), name_start,
                name_end, token.start, self.tokens[closing].start, arguments, trailing,
            )
            self.calls.append(call)
            for order, argument_index in enumerate(named_indices):
                self.occurrences.append((call, arguments[argument_index], argument_index, order))
        self.calls.sort(key=lambda call: call.start)
        self.occurrences.sort(key=lambda occurrence: occurrence[1].key_start)


def is_lexical_begin_keyword(index, token_index):
    """Classify one indexed `begin` token using the shared keyword exclusions."""
    if (type(token_index) is not int or not 0 <= token_index < len(index.tokens)):
        return False
    token = index.tokens[token_index]
    if not token.identifier or token.text != b"begin" or index._member_token(token_index):
        return False
    if token_index:
        previous = index.tokens[token_index - 1]
        if previous.text == b"def":
            return False  # A method name token, not a control keyword.
        if previous.text == b":" and previous.end == token.start:
            return False  # A symbol such as :begin.
    return True


def lexical_begin_keyword_spans(source, *, source_index=None):
    """Return real `begin` keywords, including those in interpolation code.

    Quoted text and comments remain inert. The regular named-call token stream
    intentionally treats an interpolated string as one literal, so use an
    iterative, source-bounded worklist for its outermost `#{...}` code regions.
    This is an inventory helper, not a Crystal parser.
    """
    if type(source) is not bytes:
        raise ValueError("Begin source inventory requires exact bytes")
    try:
        source.decode("utf-8", "strict")
    except UnicodeDecodeError as exc:
        raise ValueError("Begin source inventory is not valid UTF-8") from exc

    if source_index is not None and (
        type(source_index) is not _SourceIndex or source_index.source != source
    ):
        raise ValueError("Begin source inventory index differs from exact source bytes")

    result = []
    if source_index is not None and not source_index.begin_inventory:
        raise ValueError("Begin source inventory requires its exhaustive source index")
    worklist = [(source, 0, source_index)]
    scheduled_regions = 1
    while worklist:
        region, offset, index = worklist.pop()
        if index is None:
            index = _SourceIndex(region, begin_inventory=True)
        if not index.interpolation_inventory_complete:
            raise ValueError(
                "Begin source interpolation inventory is incomplete for an interpolating percent or regex literal"
            )
        for token_index, token in enumerate(index.tokens):
            if is_lexical_begin_keyword(index, token_index):
                result.append((offset + token.start, offset + token.end))

        ranges = sorted(index.interpolation_ranges, key=lambda pair: (pair[0], -pair[1]))
        outermost = []
        covered_end = -1
        for start, end in ranges:
            if (type(start) is not int or type(end) is not int
                    or start < 0 or start > end or end > len(region)):
                raise ValueError("Begin source interpolation range is invalid")
            if start < covered_end:
                if end > covered_end:
                    raise ValueError("Begin source interpolation ranges overlap without nesting")
                continue
            if start == end:
                continue
            outermost.append((start, end))
            covered_end = end
        for start, end in outermost:
            scheduled_regions += 1
            if scheduled_regions > len(source) + 1:
                raise ValueError("Begin source interpolation worklist exceeds its source-byte bound")
            worklist.append((region[start:end], offset + start, None))
    return tuple(sorted(result))


def _span(value):
    if type(value) is dict:
        start, end = value.get("start_byte"), value.get("end_byte")
    elif type(value) in (tuple, list) and len(value) == 2:
        start, end = value
    else:
        raise ValueError("named-call wire span has invalid shape")
    if type(start) is not int or type(end) is not int:
        raise ValueError("named-call wire span has invalid byte endpoints")
    return start, end


def _valid_source_identifier_spelling(name):
    if type(name) is not str or not name:
        return False
    content = name[:-1] if name[-1] in ("?", "!") else name
    if not content:
        return False

    def start_character(character):
        codepoint = ord(character)
        return (0x41 <= codepoint <= 0x5A or 0x61 <= codepoint <= 0x7A
                or codepoint == 0x5F or codepoint > 0x9F)

    first = ord(content[0])
    if not (0x61 <= first <= 0x7A or first == 0x5F or first > 0x9F):
        return False
    return all(start_character(character) or "0" <= character <= "9"
               for character in content[1:])


def _validate_named_value_var_descendants(value_index, value_span, nodes, children, spans, source):
    pending = [value_index]
    visited = set()
    while pending:
        node_index = pending.pop()
        if (type(node_index) is not int or not 0 <= node_index < len(nodes)
                or node_index in visited):
            raise ValueError("NamedArgument value subtree is not a tree")
        visited.add(node_index)
        node = nodes[node_index]
        if type(node) is not dict:
            raise ValueError("NamedArgument value subtree has an invalid node")

        child_list = children[node_index]
        if type(child_list) is not list:
            raise ValueError("NamedArgument value subtree has invalid children")
        pending.extend(child_list)

        if node.get("kind") != "Var":
            continue
        name = node.get("name")
        if not _valid_source_identifier_spelling(name):
            raise ValueError("NamedArgument value Var has invalid identifier spelling")
        try:
            name_bytes = name.encode("utf-8", "strict")
            var_start, var_end = _span(spans[node_index])
        except (UnicodeEncodeError, ValueError, IndexError, TypeError) as exc:
            raise ValueError("NamedArgument value Var has invalid source identity") from exc
        if (
            var_start >= var_end
            or var_start < value_span[0]
            or var_end > value_span[1]
            or var_end > len(source)
            or source[var_start:var_end] != name_bytes
        ):
            raise ValueError("NamedArgument value Var name differs from its exact source span")


def _neutral_named_metadata(node):
    return (
        node.get("value") is None
        and node.get("call_form") is None
        and node.get("path_is_absolute") is False
        and node.get("is_struct") is False
        and node.get("is_abstract") is False
        and node.get("visibility") is None
        and node.get("end_span") is None
        and node.get("integer_literal") is None
        and node.get("header_span") is None
        and node.get("block_parameters") == []
    )


def _only_horizontal_space(source, start, end, *, nonempty=False):
    if start > end or start < 0 or end > len(source):
        return False
    gap = source[start:end]
    return (bool(gap) or not nonempty) and all(byte in (0x20, 0x09) for byte in gap)


def _validate_named_method_header(method_index, nodes, children, spans, parents,
                                  source, index, token_by_start, token_index_by_start):
    method = nodes[method_index]
    method_children = children[method_index]
    method_span = _span(method.get("span"))
    method_start, method_end = method_span
    end_span = _span(method.get("end_span"))
    if (
        method.get("kind") != "MethodDef"
        or method_start >= method_end
        or method_end != end_span[1]
        or source[end_span[0]:end_span[1]] != b"end"
        or (end_token := token_by_start.get(end_span[0])) is None
        or end_token.end != end_span[1]
        or end_token.text != b"end"
        or (def_token := token_by_start.get(method_start)) is None
        or def_token.text != b"def"
        or def_token.end != method_start + 3
    ):
        raise ValueError("named call MethodDef does not own its exact def-to-end source span")

    name_span = _span(method.get("name_span"))
    name = method.get("name")
    if type(name) is not str:
        raise ValueError("named call MethodDef has no exact source name")
    try:
        name_bytes = name.encode("utf-8", "strict")
    except UnicodeEncodeError as error:
        raise ValueError("named call MethodDef name is not valid UTF-8") from error
    name_token = token_by_start.get(name_span[0])
    if (
        name_span[0] < def_token.end
        or name_span[1] > method_end
        or name_token is None
        or not name_token.identifier
        or name_token.end != name_span[1]
        or name_token.text != name_bytes
        or source[name_span[0]:name_span[1]] != name_bytes
    ):
        raise ValueError("named call MethodDef name_span does not own its exact source name")

    if len(method_children) == 2:
        signature_index, body_index = method_children
        if (
            nodes[signature_index].get("kind") != "MethodSignature"
            or nodes[body_index].get("kind") != "MethodBody"
            or parents[signature_index] != method_index
            or parents[body_index] != method_index
            or not _only_horizontal_space(source, def_token.end, name_span[0], nonempty=True)
        ):
            raise ValueError("named call receiver-free MethodDef header or child slots are invalid")
        return body_index

    if len(method_children) != 3:
        raise ValueError("named call receiver MethodDef has invalid child slots")
    receiver_index, signature_index, body_index = method_children
    receiver = nodes[receiver_index]
    if (
        receiver.get("kind") != "MethodSelfReceiver"
        or receiver.get("value") != "self"
        or children[receiver_index]
        or nodes[signature_index].get("kind") != "MethodSignature"
        or nodes[body_index].get("kind") != "MethodBody"
        or parents[receiver_index] != method_index
        or parents[signature_index] != method_index
        or parents[body_index] != method_index
    ):
        raise ValueError("named call self MethodDef receiver, signature, or body slots are invalid")

    receiver_start, receiver_end = _span(receiver.get("span"))
    receiver_token = token_by_start.get(receiver_start)
    if (
        receiver_start <= def_token.end
        or receiver_end > name_span[0]
        or not _only_horizontal_space(source, def_token.end, receiver_start, nonempty=True)
        or source[receiver_start:receiver_end] != b"self"
        or receiver_token is None
        or receiver_token.text != b"self"
        or receiver_token.end != receiver_end
        or source[receiver_end:receiver_end + 1] != b"."
        or name_span[0] != receiver_end + 1
    ):
        raise ValueError("named call self MethodDef receiver does not match its exact source header")
    return body_index


def _validate_method_body_ancestry(call_index, nodes, children, spans, parents,
                                   parent_slots, source, index,
                                   token_by_start, token_index_by_start):
    current = call_index
    while True:
        parent_index = parents[current]
        if parent_index < 0:
            raise ValueError("source-owned named call is detached from a method body")
        parent = nodes[parent_index]
        child_slot = parent_slots[current]
        kind = parent.get("kind")
        if kind == "MethodBody":
            method_index = parents[parent_index]
            if method_index < 0:
                raise ValueError("named call MethodBody has no MethodDef owner")
            method = nodes[method_index]
            body_index = _validate_named_method_header(
                method_index, nodes, children, spans, parents, source,
                index, token_by_start, token_index_by_start,
            )
            if body_index != parent_index:
                raise ValueError("named call MethodBody is not in its exact MethodDef body slot")
            member_index = method_index
            member_parent = parents[method_index]
            if member_parent >= 0 and nodes[member_parent].get("kind") == "VisibilityModifier":
                wrapper = nodes[member_parent]
                visibility = wrapper.get("visibility")
                keyword = b"private" if visibility == "Private" else b"protected" if visibility == "Protected" else None
                method_start = _span(method.get("span"))[0]
                wrapper_start, wrapper_end = _span(wrapper.get("span"))
                keyword_end = wrapper_start + (len(keyword) if keyword else 0)
                if (
                    keyword is None
                    or len(children[member_parent]) != 1
                    or children[member_parent][0] != method_index
                    or wrapper_end != _span(method.get("span"))[1]
                    or source[wrapper_start:keyword_end] != keyword
                    or not _only_horizontal_space(source, keyword_end, method_start, nonempty=True)
                    or (wrapper_token := token_by_start.get(wrapper_start)) is None
                    or wrapper_token.text != keyword
                    or wrapper_token.end != keyword_end
                    or source[method_start:method_start + 3] != b"def"
                ):
                    raise ValueError("named call MethodDef visibility wrapper is invalid")
                member_index = member_parent
            else:
                # A source visibility keyword changes the AST owner to a
                # VisibilityModifier. If that wrapper was pruned, both
                # receiver-free and direct-self methods retain the keyword
                # immediately before the exact def token in source.
                method_start = _span(method.get("span"))[0]
                previous_index = token_index_by_start[method_start] - 1
                if previous_index >= 0:
                    previous = index.tokens[previous_index]
                    if (
                        previous.text in (b"private", b"protected", b"public")
                        and _only_horizontal_space(source, previous.end, method_start, nonempty=True)
                    ):
                        raise ValueError("named call MethodDef is missing its source-owned visibility wrapper")
            body_index = parents[member_index]
            if body_index < 0 or nodes[body_index].get("kind") != "NominalBody":
                raise ValueError("named call MethodDef is outside a nominal body")
            owner_index = parents[body_index]
            if (
                owner_index < 0
                or nodes[owner_index].get("kind") not in ("ModuleDef", "ClassDef")
                or not children[owner_index]
                or children[owner_index][-1] != body_index
            ):
                raise ValueError("named call nominal body has no module or class owner")
            return
        if kind in _BLOCKED_ANCESTORS or kind not in _EXPRESSION_ANCESTORS:
            raise ValueError("source-owned named call crosses a non-expression ownership boundary")
        if child_slot < 0 or child_slot >= len(children[parent_index]) or children[parent_index][child_slot] != current:
            raise ValueError("named call expression ancestry disagrees with parent map")
        if (kind == "Call"
                and parent.get("call_form") in ("Receiver", "ReceiverParenthesized", "ReceiverParenthesizedShorthand")
                and children[parent_index]):
            if nodes[children[parent_index][0]].get("kind") == "Path":
                raise ValueError("path-receiver call ancestry is outside this named-call slice")
        current = parent_index


def validate_named_call_arguments_wire(nodes, child_slots, spans, source_bytes,
                                       *, begin_protected_call_indices=frozenset()):
    """Validate byte-derived named-call ownership in one candidate wire tree."""
    if type(source_bytes) is not bytes or not (len(nodes) == len(child_slots) == len(spans)):
        raise ValueError("named-call wire inputs have inconsistent shapes")
    if type(begin_protected_call_indices) not in (set, frozenset):
        raise ValueError("Begin protected-call bridge is not a closed index set")
    if any(type(call_index) is not int or not 0 <= call_index < len(nodes)
           or nodes[call_index].get("kind") != "Call"
           for call_index in begin_protected_call_indices):
        raise ValueError("Begin protected-call bridge does not identify exact Call nodes")
    index = _SourceIndex(source_bytes)
    token_by_start = {token.start: token for token in index.tokens}
    token_index_by_start = {token.start: token_index for token_index, token in enumerate(index.tokens)}
    parents = [-1] * len(nodes)
    parent_slots = [-1] * len(nodes)
    for parent_index, child_list in enumerate(child_slots):
        for slot, child_index in enumerate(child_list):
            if type(child_index) is not int or not 0 <= child_index < len(nodes) or parents[child_index] != -1:
                raise ValueError("named-call wire parent map is invalid")
            parents[child_index] = parent_index
            parent_slots[child_index] = slot
    if sum(parent_index == -1 for parent_index in parents) != 1:
        raise ValueError("named-call wire tree has no unique root")

    named_by_key = defaultdict(list)
    calls_by_span = defaultdict(list)
    for node_index, node in enumerate(nodes):
        if node.get("kind") == "NamedArgument":
            name_span = node.get("name_span")
            if type(name_span) is not dict or type(name_span.get("start_byte")) is not int:
                raise ValueError("NamedArgument has no exact key start")
            named_by_key[name_span["start_byte"]].append(node_index)
        elif node.get("kind") == "Call":
            calls_by_span[spans[node_index]].append(node_index)

    sealed_keys = set()
    for call, argument, argument_index, _ in index.occurrences:
        key_start = argument.key_start
        named_candidates = named_by_key.get(key_start, [])
        if len(named_candidates) != 1 or key_start in sealed_keys:
            raise ValueError("source named key does not have exactly one candidate NamedArgument")
        named_index = named_candidates[0]
        node = nodes[named_index]
        try:
            name_span = _span(node.get("name_span"))
        except ValueError as exc:
            raise ValueError("NamedArgument key span is invalid") from exc
        if (
            node.get("kind") != "NamedArgument"
            or node.get("name") != argument.key
            or name_span != (argument.key_start, argument.key_end)
            or spans[named_index] != (argument.start, argument.end)
            or len(child_slots[named_index]) != 1
            or not _neutral_named_metadata(node)
        ):
            raise ValueError("NamedArgument node does not match its exact source key and value span")
        value_index = child_slots[named_index][0]
        if spans[value_index] != (argument.value_start, argument.value_end):
            raise ValueError("NamedArgument value child does not match exact source expression span")
        if nodes[value_index].get("kind") not in _EXPRESSION_VALUES:
            raise ValueError("NamedArgument value child is outside the supported expression-value domain")
        _validate_named_value_var_descendants(
            value_index, (argument.value_start, argument.value_end),
            nodes, child_slots, spans, source_bytes,
        )

        call_candidates = calls_by_span.get((call.start, call.end), [])
        if len(call_candidates) != 1:
            raise ValueError("source named key does not have one exact Call owner")
        call_index = call_candidates[0]
        call_node = nodes[call_index]
        try:
            call_name_span = _span(call_node.get("name_span"))
        except ValueError as exc:
            raise ValueError("candidate Call name span is invalid") from exc
        if (
            call_node.get("call_form") != call.form
            or call_node.get("name") != call.name
            or call_name_span != (call.name_start, call.name_end)
        ):
            raise ValueError("candidate Call identity differs from source-derived call facts")

        receiver_offset = 1 if call.receiver is not None else 0
        call_children = child_slots[call_index]
        if len(call_children) != len(call.arguments) + receiver_offset:
            raise ValueError("candidate Call child count differs from source argument count")
        if call.receiver is not None:
            receiver_child = call_children[0]
            if spans[receiver_child] != call.receiver:
                raise ValueError("candidate receiver child differs from source-derived receiver span")
        for source_argument_index, source_argument in enumerate(call.arguments):
            child_index = call_children[source_argument_index + receiver_offset]
            if spans[child_index] != (source_argument.start, source_argument.end):
                raise ValueError("candidate Call child order or argument span differs from source")
            if source_argument.key is not None:
                source_named = named_by_key.get(source_argument.key_start, [])
                if len(source_named) != 1 or child_index != source_named[0]:
                    raise ValueError("candidate named argument occupies the wrong Call child slot")
        expected_child_slot = argument_index + receiver_offset
        if (
            expected_child_slot >= len(call_children)
            or call_children[expected_child_slot] != named_index
            or parents[named_index] != call_index
            or parent_slots[named_index] != expected_child_slot
        ):
            raise ValueError("NamedArgument parent or child order differs from the nearest source Call")
        begin_bridge_owned = call_index in begin_protected_call_indices
        attached_block_owned = False if begin_bridge_owned else _attached_block_validator()(
            index, call, call_index, argument, nodes, child_slots, spans,
            parents, parent_slots,
        )
        if call.receiver is not None and nodes[call_children[0]].get("kind") == "Path" and not attached_block_owned:
            if not begin_bridge_owned:
                raise ValueError("path-receiver calls are outside this named-call slice")
        if not attached_block_owned and not begin_bridge_owned:
            _validate_method_body_ancestry(
                call_index, nodes, child_slots, spans, parents, parent_slots,
                source_bytes, index, token_by_start, token_index_by_start,
            )
        sealed_keys.add(key_start)

    for node in nodes:
        if node.get("kind") == "NamedArgument":
            key_start = node["name_span"]["start_byte"]
            if key_start not in sealed_keys or len(named_by_key[key_start]) != 1:
                raise ValueError("candidate NamedArgument has no reverse source ownership proof")
