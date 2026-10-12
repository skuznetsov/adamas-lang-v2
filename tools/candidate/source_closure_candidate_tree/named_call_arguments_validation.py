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
    def __init__(self, source):
        if type(source) is not bytes:
            raise ValueError("named-call source must be exact bytes")
        try:
            source.decode("utf-8", "strict")
        except UnicodeDecodeError as exc:
            raise ValueError("named-call source is not valid UTF-8") from exc
        self.source = source
        self.tokens = []
        self.matching = {}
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
                cursor = self._skip_quoted(cursor, byte)
                token = _Token(b"<literal>", start, cursor, line_before=line_before, kind="literal")
            elif byte == 0x27:
                cursor = self._skip_quoted(cursor, byte, allow_interpolation=False)
                token = _Token(b"<literal>", start, cursor, line_before=line_before, kind="literal")
            elif byte == 0x25 and self._literal_can_start():
                end = self._skip_percent_literal(cursor)
                if end is None:
                    cursor += 1
                    token = _Token(b"%", start, cursor, line_before=line_before)
                else:
                    cursor = end
                    token = _Token(b"<literal>", start, cursor, line_before=line_before, kind="literal")
            elif byte == 0x2f and self._regex_can_start():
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
        frames = [["string", quote, triple, 0, allow_interpolation]]
        cursor = start + (3 if triple else 1)
        while cursor < len(source) and frames:
            mode, delimiter, is_triple, _, interpolation = frames[-1]
            byte = source[cursor]
            if mode == "string":
                if byte == 0x5c:
                    cursor += 2
                    continue
                if interpolation and delimiter == 0x22 and source.startswith(b"#{", cursor):
                    frames.append(["code", 0, False, 1, False])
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
            if byte in (0x22, 0x27):
                nested_triple = byte == 0x22 and source.startswith(b'"""', cursor)
                frames.append(["string", byte, nested_triple, 0, byte == 0x22])
                cursor += 3 if nested_triple else 1
                continue
            if byte == 0x7b:
                frames[-1][3] += 1
            elif byte == 0x7d:
                frames[-1][3] -= 1
                if frames[-1][3] == 0:
                    frames.pop()
            elif byte == 0x5c:
                cursor += 2
                continue
            cursor += self._utf8_width(byte)
        if frames:
            raise ValueError("unterminated quoted source literal")
        return cursor

    def _literal_can_start(self):
        if not self.tokens:
            return True
        previous = self.tokens[-1]
        return not (previous.kind == "literal" or
                    previous.identifier and previous.text not in _KEYWORDS or
                    previous.text in (b")", b"]", b"}"))

    def _skip_percent_literal(self, start):
        source = self.source
        cursor = start + 1
        if cursor < len(source) and source[cursor] in b"qQwWiIrxs":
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
                    return cursor
                continue
            cursor += self._utf8_width(byte)
        raise ValueError("unterminated percent source literal")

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


def _validate_method_body_ancestry(call_index, nodes, children, parents, parent_slots, source):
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
            method_children = children[method_index]
            if (
                method.get("kind") != "MethodDef"
                or len(method_children) != 2
                or nodes[method_children[0]].get("kind") != "MethodSignature"
                or method_children[1] != parent_index
            ):
                raise ValueError("named call is not inside a receiver-free nominal MethodDef")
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
                    or not all(byte in (0x20, 0x09, 0x0c) for byte in source[keyword_end:method_start])
                    or source[method_start:method_start + 3] != b"def"
                ):
                    raise ValueError("named call MethodDef visibility wrapper is invalid")
                member_index = member_parent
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


def validate_named_call_arguments_wire(nodes, child_slots, spans, source_bytes):
    """Validate byte-derived named-call ownership in one candidate wire tree."""
    if type(source_bytes) is not bytes or not (len(nodes) == len(child_slots) == len(spans)):
        raise ValueError("named-call wire inputs have inconsistent shapes")
    index = _SourceIndex(source_bytes)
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
        attached_block_owned = _attached_block_validator()(
            index, call, call_index, argument, nodes, child_slots, spans,
            parents, parent_slots,
        )
        if call.receiver is not None and nodes[call_children[0]].get("kind") == "Path" and not attached_block_owned:
            raise ValueError("path-receiver calls are outside this named-call slice")
        if not attached_block_owned:
            _validate_method_body_ancestry(call_index, nodes, child_slots, parents, parent_slots, source_bytes)
        sealed_keys.add(key_start)

    for node in nodes:
        if node.get("kind") == "NamedArgument":
            key_start = node["name_span"]["start_byte"]
            if key_start not in sealed_keys or len(named_by_key[key_start]) != 1:
                raise ValueError("candidate NamedArgument has no reverse source ownership proof")
