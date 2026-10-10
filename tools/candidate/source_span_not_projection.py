"""Source-owned validation for the opt-in prefix-Not AST projection.

The provenance index is deliberately byte-only and conservative. It recognizes
only the token boundaries needed to distinguish an authored prefix ``!`` from
suffix/operator/comment/string bytes; parser state remains the syntax authority.
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum, auto
from typing import Any


NOT_SCHEMA = "unary-not-v1"
_COMMON_FIELDS = {
    "ref",
    "kind",
    "span",
    "path_is_absolute",
    "is_struct",
    "is_abstract",
    "children",
}

# Match the expression atoms admitted by the frontend Not shape validator.
# Direct Expressions is deliberately omitted: parenthesized expressions have
# their own one-child wrapper, while a multi-statement Expressions node could
# otherwise make a forged Not swallow following statements.
_NOT_OPERAND_KINDS = frozenset({
    "ExpressionsParen",
    "NumberLiteral",
    "BoolLiteral",
    "NilLiteral",
    "Var",
    "Path",
    "Call",
    "CallWithBlock",
    "StringLiteral",
    "InstanceVariable",
    "ReadInstanceVar",
    "ClassVariable",
    "NilPredicate",
    "NilableCast",
    "If",
    "While",
    "Unless",
    "Not",
})


class _Previous(Enum):
    START = auto()
    IDENTIFIER = auto()
    PREFIX_KEYWORD = auto()
    DOT = auto()
    PREFIX_OPERATOR = auto()
    OPENING_DELIMITER = auto()
    COMMA = auto()
    BANG = auto()
    OTHER = auto()
    STATEMENT_BOUNDARY = auto()


class PrefixNotSourceIndex:
    """One demand-driven scan of source bytes for standalone prefix-bang tokens."""

    _PREFIX_KEYWORDS = frozenset({b"if", b"unless", b"while", b"return", b"when", b"elsif"})
    _PREFIX_OPERATOR_BYTES = frozenset(b"=: +-*/%&|^~<>?".replace(b" ", b""))

    def __init__(self, source: bytes):
        if not isinstance(source, bytes):
            raise NotProjectionError("Not source index requires immutable source bytes")
        self.source = source
        try:
            source.decode("utf-8")
        except UnicodeDecodeError:
            self._stopped = True
        else:
            self._stopped = False
        self._prefix_bang_offsets: set[int] = set()
        self._cursor = 0
        self._previous = _Previous.START
        self._line_boundary = True

    def prefix_token_at(self, offset: int) -> bool:
        if type(offset) is not int or offset < 0 or offset >= len(self.source):
            return False
        if offset in self._prefix_bang_offsets:
            return True
        if self._stopped:
            return False
        self._index_through(offset)
        return offset in self._prefix_bang_offsets

    def _index_through(self, offset: int) -> None:
        while not self._stopped and self._cursor <= offset and self._cursor < len(self.source):
            byte = self.source[self._cursor]
            if byte in (0x20, 0x09):
                self._cursor += 1
            elif byte == 0x0A:
                self._line_boundary = True
                self._cursor += 1
            elif byte == 0x0D:
                if self._cursor + 1 < len(self.source) and self.source[self._cursor + 1] == 0x0A:
                    self._line_boundary = True
                    self._cursor += 2
                else:
                    self._stopped = True
            elif byte == ord("#"):
                if self.source.startswith(b"#<loc:", self._cursor):
                    self._stopped = True
                else:
                    self._skip_comment()
            elif byte == ord('"'):
                self._skip_plain_string()
            elif byte in (ord("'"), ord("%")):
                self._stopped = True
            elif byte == ord("!"):
                self._scan_bang()
            elif byte == ord(";"):
                self._previous = _Previous.STATEMENT_BOUNDARY
                self._line_boundary = False
                self._cursor += 1
            elif byte == ord("."):
                self._previous = _Previous.DOT
                self._line_boundary = False
                self._cursor += 1
            elif byte == ord(","):
                self._previous = _Previous.COMMA
                self._line_boundary = False
                self._cursor += 1
            elif byte in b"([{":
                self._previous = _Previous.OPENING_DELIMITER
                self._line_boundary = False
                self._cursor += 1
            elif byte in b")]}":
                self._previous = _Previous.OTHER
                self._line_boundary = False
                self._cursor += 1
            elif byte == ord("@"):
                self._scan_instance_or_class_variable()
            elif ord("0") <= byte <= ord("9"):
                self._scan_number()
            else:
                codepoint, _width = self._codepoint_at(self._cursor)
                if self._identifier_start(codepoint):
                    self._scan_identifier()
                elif byte in self._PREFIX_OPERATOR_BYTES:
                    self._previous = _Previous.PREFIX_OPERATOR
                    self._line_boundary = False
                    self._cursor += self._operator_width()
                else:
                    # Unknown preceding syntax cannot establish prefix ownership.
                    self._stopped = True

    def _scan_bang(self) -> None:
        if self._cursor + 1 < len(self.source) and self.source[self._cursor + 1] in (ord("="), ord("~")):
            self._previous = _Previous.PREFIX_OPERATOR
            self._line_boundary = False
            if (
                self.source[self._cursor + 1] == ord("=")
                and self._cursor + 2 < len(self.source)
                and self.source[self._cursor + 2] == ord("=")
            ):
                self._cursor += 3
            else:
                self._cursor += 2
            return

        is_prefix = self._prefix_position()
        if is_prefix:
            self._prefix_bang_offsets.add(self._cursor)
        # Only an authored prefix starts a nested `!!` run. A member/suffix
        # bang must not lend prefix provenance to the next adjacent byte.
        self._previous = _Previous.BANG if is_prefix else _Previous.OTHER
        self._line_boundary = False
        self._cursor += 1

    def _prefix_position(self) -> bool:
        if self._previous is _Previous.DOT:
            return False
        if self._line_boundary:
            return True
        return self._previous in {
            _Previous.START,
            _Previous.PREFIX_KEYWORD,
            _Previous.PREFIX_OPERATOR,
            _Previous.OPENING_DELIMITER,
            _Previous.COMMA,
            _Previous.BANG,
            _Previous.STATEMENT_BOUNDARY,
        }

    def _skip_comment(self) -> None:
        while self._cursor < len(self.source) and self.source[self._cursor] not in (0x00, 0x0A):
            if (
                self.source[self._cursor] == 0x0D
                and (self._cursor + 1 >= len(self.source) or self.source[self._cursor + 1] != 0x0A)
            ):
                self._stopped = True
                return
            self._cursor += self._codepoint_width_at(self._cursor)

    def _skip_plain_string(self) -> None:
        cursor = self._cursor + 1
        while cursor < len(self.source):
            byte = self.source[cursor]
            if byte == ord('"'):
                self._cursor = cursor + 1
                self._previous = _Previous.OTHER
                self._line_boundary = False
                return
            if byte in (0, 0x0A, 0x0D, ord("\\")) or (
                byte == ord("#") and cursor + 1 < len(self.source) and self.source[cursor + 1] == ord("{")
            ):
                self._stopped = True
                return
            cursor += self._codepoint_width_at(cursor)
        self._stopped = True

    def _scan_instance_or_class_variable(self) -> None:
        cursor = self._cursor + 1
        if cursor < len(self.source) and self.source[cursor] == ord("@"):
            cursor += 1
        if cursor >= len(self.source):
            self._stopped = True
            return
        codepoint, width = self._codepoint_at(cursor)
        if not self._identifier_start(codepoint) or self.source[cursor] == ord("_"):
            self._stopped = True
            return
        cursor += width
        while cursor < len(self.source):
            codepoint, width = self._codepoint_at(cursor)
            if not self._identifier_part(codepoint):
                break
            cursor += width
        self._cursor = cursor
        self._previous = _Previous.IDENTIFIER
        self._line_boundary = False

    def _scan_number(self) -> None:
        while self._cursor < len(self.source) and ord("0") <= self.source[self._cursor] <= ord("9"):
            self._cursor += 1
        self._previous = _Previous.OTHER
        self._line_boundary = False

    def _scan_identifier(self) -> None:
        start = self._cursor
        _codepoint, width = self._codepoint_at(self._cursor)
        self._cursor += width
        while self._cursor < len(self.source):
            codepoint, width = self._codepoint_at(self._cursor)
            if not self._identifier_part(codepoint):
                break
            self._cursor += width
        if (
            self._cursor < len(self.source)
            and self.source[self._cursor] in (ord("?"), ord("!"))
            and not (self._cursor + 1 < len(self.source) and self.source[self._cursor + 1] == ord("="))
        ):
            self._cursor += 1
        self._previous = (
            _Previous.PREFIX_KEYWORD
            if self.source[start : self._cursor] in self._PREFIX_KEYWORDS
            else _Previous.IDENTIFIER
        )
        self._line_boundary = False

    def _codepoint_at(self, offset: int) -> tuple[int, int]:
        first = self.source[offset]
        if first < 0x80:
            return first, 1
        if first < 0xE0:
            width = 2
            value = first & 0x1F
        elif first < 0xF0:
            width = 3
            value = first & 0x0F
        else:
            width = 4
            value = first & 0x07
        for byte in self.source[offset + 1 : offset + width]:
            value = (value << 6) | (byte & 0x3F)
        return value, width

    def _codepoint_width_at(self, offset: int) -> int:
        first = self.source[offset]
        return 1 if first < 0x80 else 2 if first < 0xE0 else 3 if first < 0xF0 else 4

    @staticmethod
    def _identifier_start(codepoint: int) -> bool:
        return (
            0x41 <= codepoint <= 0x5A
            or 0x61 <= codepoint <= 0x7A
            or codepoint == 0x5F
            or codepoint > 0x9F
        )

    @classmethod
    def _identifier_part(cls, codepoint: int) -> bool:
        return cls._identifier_start(codepoint) or 0x30 <= codepoint <= 0x39

    def _operator_width(self) -> int:
        start = self._cursor
        first = self.source[start]
        if (
            first in b"=<>&|"
            and start + 1 < len(self.source)
            and self.source[start + 1] == first
        ):
            return 2
        if (
            first in b"=<>"
            and start + 1 < len(self.source)
            and self.source[start + 1] == ord("=")
        ):
            return 2
        return 1


class NotProjectionError(ValueError):
    """Raised when a candidate Not node does not own its source prefix."""


@dataclass(frozen=True, slots=True)
class NotCallBlockOwnershipPlan:
    """Ephemeral object-identity proof for the admitted nominal Not/block route."""

    source: bytes
    root: dict[str, Any]
    edges: tuple[tuple[dict[str, Any], dict[str, Any]], ...]

    def authenticates_edge(
        self,
        source: bytes,
        root: dict[str, Any] | None,
        parent: dict[str, Any],
        child: dict[str, Any],
    ) -> bool:
        if source is not self.source or root is not self.root:
            return False
        if not any(candidate_parent is parent and candidate_child is child
                   for candidate_parent, candidate_child in self.edges):
            return False
        children = parent.get("children")
        return (
            isinstance(children, list)
            and sum(candidate is child for candidate in children) == 1
        )


def _fail(message: str) -> None:
    raise NotProjectionError(message)


def _span(
    projector: Any,
    raw: Any,
    where: str,
    *,
    field: str = "span",
) -> tuple[int, int]:
    if not isinstance(raw, dict):
        _fail(f"{where} is not a candidate node")
    value = raw.get(field)
    if (
        not isinstance(value, list)
        or len(value) != 2
        or not all(type(part) is int for part in value)
        or value[0] < 0
        or value[1] < value[0]
        or value[1] > len(projector.source)
    ):
        _fail(f"{where} has an invalid {field}")
    return value[0], value[1]


def build_source_index(source: bytes) -> PrefixNotSourceIndex:
    return PrefixNotSourceIndex(source)


def build_call_block_ownership_plan(
    projector: Any,
    root: dict[str, Any],
    source_index: PrefixNotSourceIndex,
) -> NotCallBlockOwnershipPlan | None:
    """Prove a statement-local Not chain on a direct nominal method spine.

    The plan is rooted in the exact complete raw tree and source object. It is
    deliberately limited to a direct ClassDef/ModuleDef nominal body and the
    initial expression spine of an authored method-body statement; it never
    grants from a caller-supplied context string or from a detached subtree.
    """
    source = projector.source
    if (
        not isinstance(source, bytes)
        or source is not source_index.source
        or not isinstance(root, dict)
        or root.get("kind") not in {"ClassDef", "ModuleDef"}
    ):
        return None

    nodes: list[dict[str, Any]] = []
    parents: dict[int, dict[str, Any] | None] = {}
    pending: list[tuple[dict[str, Any], dict[str, Any] | None]] = [(root, None)]
    object_ids: set[int] = set()
    refs: set[int] = set()
    while pending:
        node, parent = pending.pop()
        if id(node) in object_ids:
            _fail("Not ownership source tree contains a repeated node object")
        object_ids.add(id(node))
        parents[id(node)] = parent
        ref = node.get("ref")
        if type(ref) is not int or ref < 0 or ref in refs:
            _fail("Not ownership source tree requires unique nonnegative candidate refs")
        refs.add(ref)
        if not isinstance(node.get("kind"), str):
            _fail("Not ownership source tree node has no syntax kind")
        children = node.get("children")
        if not isinstance(children, list) or any(not isinstance(child, dict) for child in children):
            _fail("Not ownership source tree requires ordered child-node lists")
        nodes.append(node)
        pending.extend((child, node) for child in reversed(children))

    edges: list[tuple[dict[str, Any], dict[str, Any]]] = []
    for owner in nodes:
        if owner.get("kind") not in {"ClassDef", "ModuleDef"}:
            continue
        owner_body = _source_authentic_nominal_chain(projector, owner, parents)
        if owner_body is None:
            continue
        for member in owner_body["children"]:
            if member.get("kind") != "MethodDef":
                # Visibility wrappers and other nominal members do not own this route.
                continue
            if not _source_authentic_method(projector, owner, owner_body, member):
                continue
            method_children = member["children"]
            if len(method_children) == 2 and [child.get("kind") for child in method_children] == [
                "MethodSignature", "MethodBody",
            ]:
                method_body = method_children[1]
            elif len(method_children) == 3 and [child.get("kind") for child in method_children] == [
                "MethodSelfReceiver", "MethodSignature", "MethodBody",
            ]:
                method_body = method_children[2]
            else:
                continue
            body_children = method_body["children"]
            if len(body_children) != 1:
                continue
            authored = body_children[0]
            if authored.get("kind") == "Expressions":
                statements = authored.get("children")
                if not isinstance(statements, list) or any(not isinstance(item, dict) for item in statements):
                    continue
                if not statements:
                    continue
            else:
                statements = [authored]
            previous_end = -1
            authored_span = _span(projector, authored, "authored method body")
            for statement in statements:
                try:
                    statement_start, statement_end = _span(projector, statement, "method statement")
                except NotProjectionError:
                    continue
                if (
                    statement_start < authored_span[0]
                    or statement_end > authored_span[1]
                    or statement_start < previous_end
                ):
                    continue
                previous_end = statement_end
                route = _not_call_block_initial_spine(projector, source_index, statement)
                if route is None:
                    continue
                route_edges, outer_not = route
                try:
                    not_start = _span(projector, outer_not, "leading Not")[0]
                except NotProjectionError:
                    continue
                if statement_start != not_start:
                    continue
                edges.extend(route_edges)

    if not edges:
        return None
    return NotCallBlockOwnershipPlan(source, root, tuple(edges))


def _source_authentic_nominal_chain(
    projector: Any,
    owner: dict[str, Any],
    parents: dict[int, dict[str, Any] | None],
) -> dict[str, Any] | None:
    """Authenticate this nominal and every direct enclosing nominal owner."""
    current = owner
    requested_body: dict[str, Any] | None = None
    while True:
        try:
            current_body = _source_authentic_nominal_body(projector, current)
        except (NotProjectionError, ValueError):
            return None
        if current_body is None:
            return None
        if current is owner:
            requested_body = current_body
        parent_body = parents[id(current)]
        if parent_body is None:
            return requested_body
        if parent_body.get("kind") != "NominalBody":
            return None
        parent_owner = parents.get(id(parent_body))
        if (
            not isinstance(parent_owner, dict)
            or parent_owner.get("kind") not in {"ClassDef", "ModuleDef"}
            or not parent_owner.get("children")
            or parent_owner["children"][-1] is not parent_body
        ):
            return None
        try:
            current_span = _span(projector, current, "nested nominal owner")
            enclosing_body_span = _span(projector, parent_body, "enclosing NominalBody")
        except NotProjectionError:
            return None
        if not (
            enclosing_body_span[0] <= current_span[0] < current_span[1] <= enclosing_body_span[1]
        ):
            return None
        current = parent_owner


def _source_authentic_nominal_body(projector: Any, owner: dict[str, Any]) -> dict[str, Any] | None:
    """Bind the admitted Path+NominalBody shape to its header and end token.

    Generic parameters and superclass clauses are outside this narrow
    ownership corridor; their presence fails closed.
    """
    kind = owner.get("kind")
    children = owner.get("children")
    if (
        kind not in {"ClassDef", "ModuleDef"}
        or not isinstance(children, list)
        or len(children) != 2
        or children[0].get("kind") != "Path"
        or children[1].get("kind") != "NominalBody"
    ):
        return None
    owner_span = _span(projector, owner, "nominal owner")
    end_span = _span(projector, owner, "nominal owner end", field="end_span")
    path = children[0]
    body = children[-1]
    path_span = _source_authentic_path(projector, path)
    body_span = _span(projector, body, "NominalBody")
    if path_span is None:
        return None

    source = projector.source
    prefix = _nominal_header_prefix(source, owner, kind, owner_span[0])
    if prefix is None:
        return None
    path_start = owner_span[0] + prefix
    if path_span[0] != path_start or path_span[1] <= path_span[0]:
        return None
    if not _horizontal_gap(source, owner_span[0] + prefix - 1, path_start):
        return None
    if not owner_span[0] <= path_span[0] < path_span[1] <= body_span[0] <= body_span[1] < end_span[0] < end_span[1] == owner_span[1]:
        return None
    members = body.get("children")
    if not isinstance(members, list) or any(not isinstance(member, dict) for member in members):
        return None
    if not _nominal_body_header_gap(source, path_span[1], body_span[0]):
        return None
    if members:
        ordered: list[tuple[int, int]] = []
        for member in members:
            ordered.append(_span(projector, member, "nominal declaration"))
        if any(start < body_span[0] or end > body_span[1] for start, end in ordered):
            return None
        if any(ordered[index][1] > ordered[index + 1][0] for index in range(len(ordered) - 1)):
            return None
    try:
        projector._call_block_declaration_end(owner, owner_span)
    except (AttributeError, ValueError):
        return None
    return body


def _nominal_header_prefix(source: bytes, owner: dict[str, Any], kind: str, start: int) -> int | None:
    if start < 0 or start >= len(source):
        return None
    if start and _identifier_byte(source[start - 1]):
        return None
    if kind == "ModuleDef":
        if owner.get("is_struct") is not False or owner.get("is_abstract") is not False:
            return None
        token = b"module"
        cursor = start
    else:
        is_struct = owner.get("is_struct")
        is_abstract = owner.get("is_abstract")
        if type(is_struct) is not bool or type(is_abstract) is not bool or (is_struct and is_abstract):
            return None
        if is_struct:
            token = b"struct"
            cursor = start
        elif is_abstract:
            abstract = b"abstract"
            if source[start : start + len(abstract)] != abstract:
                return None
            cursor = start + len(abstract)
            after_abstract = _skip_horizontal(source, cursor)
            if after_abstract is None or after_abstract == cursor:
                return None
            class_token = b"class"
            if source[after_abstract : after_abstract + len(class_token)] != class_token:
                return None
            cursor = after_abstract + len(class_token)
            token = b""
        else:
            token = b"class"
            cursor = start
    if token:
        if source[cursor : cursor + len(token)] != token:
            return None
        cursor += len(token)
    path_start = _skip_horizontal(source, cursor)
    if path_start is None or path_start == cursor:
        return None
    return path_start - start


def _identifier_byte(byte: int) -> bool:
    """Use Crystal's conservative identifier boundary, including UTF-8 bytes."""
    return (
        byte >= 0x80
        or byte in {0x21, 0x3F, 0x5F}
        or 0x30 <= byte <= 0x39
        or 0x41 <= byte <= 0x5A
        or 0x61 <= byte <= 0x7A
    )


def _source_authentic_path(projector: Any, path: dict[str, Any]) -> tuple[int, int] | None:
    if path.get("kind") != "Path" or path.get("path_is_absolute") is not False:
        return None
    segments = path.get("children")
    if not isinstance(segments, list) or not segments:
        return None
    source = projector.source
    spans: list[tuple[int, int]] = []
    for segment in segments:
        if segment.get("kind") != "PathSegment" or segment.get("children") != []:
            return None
        name = segment.get("name")
        if not isinstance(name, str) or not name:
            return None
        span = _span(projector, segment, "PathSegment")
        if source[span[0] : span[1]] != name.encode("utf-8"):
            return None
        spans.append(span)
    if any(spans[index][1] > spans[index + 1][0] for index in range(len(spans) - 1)):
        return None
    for index in range(len(spans) - 1):
        if source[spans[index][1] : spans[index + 1][0]].strip(b" \t") != b"::":
            return None
    path_span = _span(projector, path, "nominal owner Path")
    if path_span != (spans[0][0], spans[-1][1]):
        return None
    return path_span


def _source_authentic_method(
    projector: Any,
    owner: dict[str, Any],
    body: dict[str, Any],
    method: dict[str, Any],
) -> bool:
    children = method.get("children")
    if not isinstance(children, list):
        return False
    has_receiver = (
        len(children) == 3
        and children[0].get("kind") == "MethodSelfReceiver"
    )
    if has_receiver:
        receiver, signature, method_body = children
    elif len(children) == 2 and [child.get("kind") for child in children] == ["MethodSignature", "MethodBody"]:
        receiver = None
        signature, method_body = children
    else:
        return False
    if signature.get("kind") != "MethodSignature" or method_body.get("kind") != "MethodBody":
        return False
    source = projector.source
    try:
        method_span = _span(projector, method, "MethodDef")
        signature_span = _span(projector, signature, "MethodSignature")
        body_span = _span(projector, method_body, "MethodBody")
        closing = _span(projector, method, "MethodDef end", field="end_span")
        name_span = _span(projector, method, "MethodDef name", field="name_span")
        owner_span = _span(projector, owner, "nominal owner")
        nominal_span = _span(projector, body, "NominalBody")
    except NotProjectionError:
        return False
    if (
        method_span[0] < nominal_span[0]
        or method_span[1] > nominal_span[1]
        or not owner_span[0] <= method_span[0] < method_span[1] <= owner_span[1]
        or source[method_span[0] : method_span[0] + 3] != b"def"
        or closing[0] + 3 != closing[1]
        or closing[1] != method_span[1]
        or source[closing[0] : closing[1]] != b"end"
        or not method_span[0] + 3 <= name_span[0] < name_span[1] <= signature_span[0]
        or not method_span[0] <= signature_span[0] <= signature_span[1] <= body_span[0] <= body_span[1] < closing[0]
    ):
        return False
    try:
        projector._call_block_declaration_end(method, method_span)
    except (AttributeError, ValueError):
        return False
    name = method.get("name")
    if not isinstance(name, str) or source[name_span[0] : name_span[1]] != name.encode("utf-8"):
        return False
    valid_name = getattr(projector, "_valid_method_name", None)
    if callable(valid_name) and not valid_name(name):
        return False
    if not _horizontal_gap(source, method_span[0] + 3, receiver["span"][0] if has_receiver else name_span[0]):
        return False
    if has_receiver:
        receiver_span = _span(projector, receiver, "MethodSelfReceiver")
        if (
            receiver.get("value") != "self"
            or receiver.get("children") != []
            or source[receiver_span[0] : receiver_span[1]] != b"self"
            or source[receiver_span[1] : name_span[0]].strip(b" \t") != b"."
        ):
            return False
    if not _horizontal_gap(source, name_span[1], signature_span[0]):
        return False
    if signature_span[0] < signature_span[1] and source[signature_span[0] : signature_span[0] + 1] not in {b"(", b":"}:
        return False
    body_children = method_body.get("children")
    if not isinstance(body_children, list) or len(body_children) != 1:
        return False
    authored = body_children[0]
    authored_span = _span(projector, authored, "authored method body")
    if not (body_span[0] <= authored_span[0] <= authored_span[1] <= body_span[1]):
        return False
    if authored.get("kind") == "Expressions":
        statements = authored.get("children")
        if not isinstance(statements, list) or any(not isinstance(item, dict) for item in statements):
            return False
        previous_end = authored_span[0]
        for statement in statements:
            statement_span = _span(projector, statement, "method statement")
            if not authored_span[0] <= statement_span[0] < statement_span[1] <= authored_span[1] or statement_span[0] < previous_end:
                return False
            previous_end = statement_span[1]
    else:
        statement_span = _span(projector, authored, "method statement")
        if not body_span[0] <= statement_span[0] < statement_span[1] <= body_span[1]:
            return False
    return True


def _horizontal_gap(source: bytes, start: int, end: int) -> bool:
    return 0 <= start <= end <= len(source) and all(byte in (0x20, 0x09) for byte in source[start:end])


def _skip_horizontal(source: bytes, start: int) -> int | None:
    if not 0 <= start <= len(source):
        return None
    cursor = start
    while cursor < len(source) and source[cursor] in (0x20, 0x09):
        cursor += 1
    return cursor


def _nominal_body_header_gap(source: bytes, start: int, end: int) -> bool:
    if not 0 <= start < end <= len(source):
        return False
    cursor = start
    saw_boundary = False
    while cursor < end:
        byte = source[cursor]
        if byte in (0x20, 0x09):
            cursor += 1
        elif byte == 0x0A:
            saw_boundary = True
            cursor += 1
        elif byte == 0x0D and cursor + 1 < end and source[cursor + 1] == 0x0A:
            saw_boundary = True
            cursor += 2
        elif byte == ord(";"):
            saw_boundary = True
            cursor += 1
        elif byte == ord("#"):
            cursor += 1
            while cursor < end and source[cursor] != 0x0A:
                cursor += 1
            if cursor >= end:
                return False
        else:
            return False
    return saw_boundary


def _not_call_block_initial_spine(
    projector: Any,
    source_index: PrefixNotSourceIndex,
    statement: dict[str, Any],
) -> tuple[list[tuple[dict[str, Any], dict[str, Any]]], dict[str, Any]] | None:
    """Return authorized operator-left and Not-operand edges to one block call."""

    def not_chain(
        node: dict[str, Any],
    ) -> tuple[list[tuple[dict[str, Any], dict[str, Any]]], dict[str, Any], dict[str, Any]] | None:
        if node.get("kind") != "Not":
            return None
        try:
            operand = validate_not(projector, node, source_index)
        except NotProjectionError:
            return None
        if operand.get("kind") == "Not":
            nested = not_chain(operand)
            if nested is None:
                return None
            nested_edges, terminal, outermost = nested
            return [(node, operand), *nested_edges], terminal, node
        if operand.get("kind") == "CallWithBlock":
            return [(node, operand)], operand, node
        return None

    def initial_spine(
        node: dict[str, Any],
    ) -> tuple[list[tuple[dict[str, Any], dict[str, Any]]], dict[str, Any], dict[str, Any]] | None:
        if node.get("kind") == "Not":
            return not_chain(node)
        if node.get("kind") != "Call" or node.get("call_form") != "Operator":
            return None
        children = node.get("children")
        if not isinstance(children, list) or len(children) != 2 or any(not isinstance(item, dict) for item in children):
            return None
        receiver, right = children
        name = node.get("name")
        if not isinstance(name, str):
            return None
        try:
            operator_span = projector._operator_name_span(
                name,
                _span(projector, node, "operator Call"),
                _span(projector, receiver, "operator receiver"),
                _span(projector, right, "operator right operand"),
            )
            if node.get("name_span") is not None and _span(
                projector, node, "operator name", field="name_span",
            ) != operator_span:
                return None
        except (NotProjectionError, ValueError):
            return None
        nested = initial_spine(receiver)
        if nested is None:
            return None
        nested_edges, terminal, outermost = nested
        return [(node, receiver), *nested_edges], terminal, outermost

    route = initial_spine(statement)
    if route is None:
        return None
    edges, terminal, outermost = route
    if terminal.get("kind") != "CallWithBlock":
        return None
    return edges, outermost


def validate_not(
    projector: Any,
    raw: Any,
    source_index: PrefixNotSourceIndex,
    *,
    allow_is_a_predicate: bool = False,
) -> dict[str, Any]:
    """Validate and return the sole expression child of a raw candidate Not."""
    if not isinstance(projector.source, bytes) or source_index.source != projector.source:
        _fail("Not source index does not match the candidate source revision")
    if not isinstance(raw, dict) or set(raw) != _COMMON_FIELDS:
        _fail("Not has unexpected candidate fields")
    if raw.get("kind") != "Not":
        _fail("unary-Not projection received a non-Not candidate node")
    if any(raw.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        _fail("Not carries unrelated candidate flags")
    parent_span = _span(projector, raw, "Not")
    children = raw.get("children")
    if not isinstance(children, list) or len(children) != 1 or not isinstance(children[0], dict):
        _fail("Not must own exactly one expression child")
    child = children[0]
    operand_kind = child.get("kind")
    if not isinstance(operand_kind, str) or (
        operand_kind not in _NOT_OPERAND_KINDS
        and not (allow_is_a_predicate is True and operand_kind == "IsAPredicate")
    ):
        _fail("Not operand kind is outside the admitted expression atom set")
    child_span = _span(projector, child, "Not operand")
    start, end = parent_span
    child_start, child_end = child_span
    if (
        start >= child_start
        or child_start >= child_end
        or end != child_end
        or not source_index.prefix_token_at(start)
        or projector.source[start : start + 1] != b"!"
        or projector._skip_syntax_trivia(start + 1, child_start) != child_start
    ):
        _fail("Not must own one exact standalone prefix token, complete trivia corridor, and operand")
    return child
