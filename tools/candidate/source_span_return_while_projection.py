"""Exact, immutable root-bound grants for Return in ordinary method While bodies.

This module does not normalize or select candidate AST fields. It records only
source/control facts for one complete raw root; callers must preserve the raw
Pin independently and compare the complete projected root with it.
"""
from __future__ import annotations

from bisect import bisect_left
from dataclasses import InitVar, dataclass, field
import hashlib
import json
from typing import Any


SELECTOR = "return-while-method-v1"
RETURN_WHILE_INDEX_READ_SELECTOR = "return-while-method-index-read-v1"
MAX_NODES = 100_000
MAX_ANCESTRY = 256
_NODE_KEYS = frozenset({
    "ref", "kind", "span", "name", "value", "call_form", "name_span",
    "path_is_absolute", "is_struct", "is_abstract", "visibility",
    "end_span", "integer_literal", "header_span", "block_parameters",
    "children",
})
_EMPTY_FIELDS = (
    "name", "value", "call_form", "name_span", "visibility", "end_span",
    "integer_literal", "header_span",
)
_IDENTIFIER = frozenset(b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_?!")
_BINARY_OPERATOR_NAMES = frozenset({
    "+", "-", "*", "/", "%", "**", "==", "!=", "<", "<=", ">", ">=", "===", "=~", "!~",
    "<<", ">>", "&", "|", "^", "&&", "||",
})


class ReturnWhileProjectionError(ValueError):
    """A candidate Return cannot receive the narrow method While grant."""


class _BoundRoot:
    """Retain one raw root while keeping its repr opaque."""

    __slots__ = ("__value",)

    def __init__(self, root: dict[str, Any]):
        self.__value = root

    def is_exact(self, candidate: dict[str, Any]) -> bool:
        return candidate is self.__value

    def __repr__(self) -> str:
        return "_BoundRoot(<private>)"

    def __deepcopy__(self, memo: dict[int, Any]) -> _BoundRoot:
        # A copied plan must retain the same authority root, not duplicate it.
        return self


@dataclass(frozen=True)
class _Tree:
    nodes: tuple[dict[str, Any], ...]
    spans: tuple[tuple[int, int], ...]
    parents: tuple[int, ...]
    slots: tuple[int, ...]
    index_by_identity: dict[int, int]


@dataclass(frozen=True)
class ControlFact:
    identity: int
    kind: str
    start_byte: int
    end_byte: int
    else_byte: int | None
    else_token: str | None
    chain_member: bool


@dataclass(frozen=True)
class ChainFact:
    identity: int
    kind: str
    node_index: int
    start_byte: int
    end_byte: int
    condition_range: tuple[int, int]
    then_range: tuple[int, int]
    else_range: tuple[int, int] | None
    else_location: int | None
    linked_node_index: int | None
    final_end_range: tuple[int, int]
    explicit_else: bool


@dataclass(frozen=True)
class ReturnWhileProjectionPlan:
    """Immutable facts bound to exact source bytes and one complete raw root."""

    mode: str
    source_sha256: str
    root_identity: int
    # InitVar keeps the strong holder out of dataclasses.fields/asdict. It is
    # stored privately for in-process Pin matching; ids remain secondary.
    _root_lifetime: InitVar[_BoundRoot] = field(repr=False, compare=False)
    root_sha256: str
    granted_returns: frozenset[int]
    granted_index_reads: frozenset[int]
    control_keys: tuple[tuple[str, int, int], ...]
    control_span_facts: tuple[ControlFact, ...]
    control_identities: tuple[int, ...]
    control_facts: tuple[ControlFact, ...]
    chain_span_keys: tuple[tuple[int, int], ...]
    chain_span_facts: tuple[ChainFact, ...]
    chain_identities: tuple[int, ...]
    chain_facts: tuple[ChainFact, ...]

    def __post_init__(self, _root_lifetime: _BoundRoot) -> None:
        object.__setattr__(self, "_ReturnWhileProjectionPlan__root_lifetime", _root_lifetime)

    def matches(self, source: bytes, root: dict[str, Any]) -> bool:
        return (
            type(source) is bytes
            and type(root) is dict
            and self.__root_lifetime.is_exact(root)
            and hashlib.sha256(source).hexdigest() == self.source_sha256
            and id(root) == self.root_identity
            and _root_sha256(root) == self.root_sha256
        )

    def allows(self, raw: dict[str, Any]) -> bool:
        return type(raw) is dict and id(raw) in self.granted_returns

    def authenticates_index_read(
        self, source: bytes, root: dict[str, Any], raw: dict[str, Any],
    ) -> bool:
        return (
            self.mode == RETURN_WHILE_INDEX_READ_SELECTOR
            and self.matches(source, root)
            and type(raw) is dict
            and id(raw) in self.granted_index_reads
            and raw.get("kind") == "Call"
            and raw.get("call_form") == "IndexRead"
            and raw.get("name") == "[]"
        )

    def control_fact(self, raw: dict[str, Any]) -> ControlFact | None:
        identity = id(raw)
        index = bisect_left(self.control_identities, identity)
        if index < len(self.control_identities) and self.control_identities[index] == identity:
            return self.control_facts[index]
        return None

    def chain_fact(self, raw: dict[str, Any]) -> ChainFact | None:
        identity = id(raw)
        index = bisect_left(self.chain_identities, identity)
        if index < len(self.chain_identities) and self.chain_identities[index] == identity:
            return self.chain_facts[index]
        return None

    def control_fact_for_span(
        self, kind: str, start_byte: int, end_byte: int,
    ) -> ControlFact | None:
        key = (kind, start_byte, end_byte)
        index = bisect_left(self.control_keys, key)
        if index < len(self.control_keys) and self.control_keys[index] == key:
            if index + 1 < len(self.control_keys) and self.control_keys[index + 1] == key:
                raise ReturnWhileProjectionError("authorized control spans are not unique in the complete root")
            return self.control_span_facts[index]
        return None

    def control_fact_for_start(self, kind: str, start_byte: int) -> ControlFact | None:
        index = bisect_left(self.control_keys, (kind, start_byte, -1))
        if index >= len(self.control_keys):
            return None
        key = self.control_keys[index]
        if key[:2] != (kind, start_byte):
            return None
        if index + 1 < len(self.control_keys) and self.control_keys[index + 1][:2] == key[:2]:
            raise ReturnWhileProjectionError("authorized control starts are not unique in the complete root")
        return self.control_span_facts[index]

    def chain_fact_for_start(self, start_byte: int) -> ChainFact | None:
        index = bisect_left(self.chain_span_keys, (start_byte, -1))
        if index >= len(self.chain_span_keys) or self.chain_span_keys[index][0] != start_byte:
            return None
        if index + 1 < len(self.chain_span_keys) and self.chain_span_keys[index + 1][0] == start_byte:
            raise ReturnWhileProjectionError("authorized If-chain starts are not unique in the complete root")
        return self.chain_span_facts[index]


def _root_sha256(root: dict[str, Any]) -> str:
    try:
        encoded = json.dumps(
            root, ensure_ascii=True, allow_nan=False, sort_keys=True,
            separators=(",", ":"),
        ).encode("ascii")
    except (TypeError, ValueError, OverflowError) as error:
        raise ReturnWhileProjectionError("candidate root is not a stable JSON-shaped tree") from error
    return hashlib.sha256(encoded).hexdigest()


def _span(raw: dict[str, Any], label: str, size: int) -> tuple[int, int]:
    value = raw.get("span")
    if not isinstance(value, list) or len(value) != 2 or any(type(item) is not int for item in value):
        raise ReturnWhileProjectionError(f"{label} span is malformed")
    start, end = value
    if not 0 <= start <= end <= size:
        raise ReturnWhileProjectionError(f"{label} span escapes the authored source")
    return start, end


def _index_tree(source: bytes, root: dict[str, Any]) -> _Tree:
    if type(source) is not bytes or type(root) is not dict:
        raise ReturnWhileProjectionError("Return/While ownership requires exact source bytes and one raw root")
    try:
        source.decode("utf-8", "strict")
    except UnicodeDecodeError as error:
        raise ReturnWhileProjectionError("source is not valid UTF-8") from error

    nodes: list[dict[str, Any]] = []
    spans: list[tuple[int, int]] = []
    parents: list[int] = []
    slots: list[int] = []
    index_by_identity: dict[int, int] = {}
    refs: set[int] = set()
    pending: list[tuple[dict[str, Any], int, int]] = [(root, -1, -1)]
    while pending:
        raw, parent_index, slot = pending.pop()
        if type(raw) is not dict or id(raw) in index_by_identity:
            raise ReturnWhileProjectionError("candidate topology repeats or malforms a raw node")
        if set(raw) - _NODE_KEYS:
            raise ReturnWhileProjectionError("candidate node contains unmeasured fields")
        if len(nodes) >= MAX_NODES:
            raise ReturnWhileProjectionError("candidate tree exceeds the bounded node count")
        ref = raw.get("ref")
        kind = raw.get("kind")
        if type(ref) is not int or ref < 0 or ref in refs or type(kind) is not str or not kind:
            raise ReturnWhileProjectionError("candidate refs or node kind are malformed")
        refs.add(ref)
        span = _span(raw, f"{kind} node", len(source))
        if parent_index >= 0:
            parent_start, parent_end = spans[parent_index]
            if not parent_start <= span[0] <= span[1] <= parent_end:
                raise ReturnWhileProjectionError("candidate child escapes its parent span")
        for field in ("name_span", "end_span", "header_span"):
            extra = raw.get(field)
            if extra is not None:
                pair = _span({"span": extra}, f"{kind} {field}", len(source))
                if not span[0] <= pair[0] <= pair[1] <= span[1]:
                    raise ReturnWhileProjectionError(f"{kind} {field} escapes its node")
        children = raw.get("children")
        if not isinstance(children, list) or any(type(child) is not dict for child in children):
            raise ReturnWhileProjectionError("candidate children must be an ordered list of raw nodes")
        index = len(nodes)
        nodes.append(raw)
        spans.append(span)
        parents.append(parent_index)
        slots.append(slot)
        index_by_identity[id(raw)] = index
        for child_slot, child in reversed(list(enumerate(children))):
            pending.append((child, index, child_slot))
    return _Tree(tuple(nodes), tuple(spans), tuple(parents), tuple(slots), index_by_identity)


def _empty_metadata(raw: dict[str, Any]) -> bool:
    return (
        set(raw) <= _NODE_KEYS
        and all(raw.get(field) is None for field in _EMPTY_FIELDS)
        and raw.get("path_is_absolute") is False
        and raw.get("is_struct") is False
        and raw.get("is_abstract") is False
        and raw.get("block_parameters", []) == []
    )


def _keyword(source: bytes, start: int, token: bytes) -> bool:
    end = start + len(token)
    if start < 0 or source[start:end] != token:
        return False
    before = source[start - 1] if start else None
    after = source[end] if end < len(source) else None
    return not (
        before is not None and (before in _IDENTIFIER or before >= 0x80)
        or after is not None and (after in _IDENTIFIER or after >= 0x80)
    )


def _control_separator(
    source: bytes, start: int, end: int, *, require_break: bool = True,
) -> bool:
    """Require a complete control-separator corridor, optionally with a break."""
    if not 0 <= start <= end <= len(source) or (require_break and start == end):
        return False
    cursor = start
    saw_break = False
    while cursor < end:
        byte = source[cursor]
        if byte in (0x20, 0x09):
            cursor += 1
        elif byte in (0x0A, 0x3B):
            saw_break = True
            cursor += 1
        elif byte == 0x0D:
            if cursor + 1 >= end or source[cursor + 1] != 0x0A:
                return False
            saw_break = True
            cursor += 2
        elif byte == 0x23:
            cursor += 1
            while cursor < end and source[cursor] != 0x0A:
                cursor += 1
            if cursor >= end:
                return False
            saw_break = True
        else:
            return False
    return saw_break or not require_break


def _next_control_keyword(
    source: bytes, start: int, finish: int, spelling: bytes,
) -> int | None:
    """Find one control keyword after a required trivia boundary."""
    if not 0 <= start < finish <= len(source):
        return None
    cursor = start
    while cursor < finish:
        byte = source[cursor]
        if byte in (0x20, 0x09):
            cursor += 1
        elif byte in (0x0A, 0x3B):
            cursor += 1
        elif byte == 0x0D:
            if cursor + 1 >= finish or source[cursor + 1] != 0x0A:
                return None
            cursor += 2
        elif byte == 0x23:
            cursor += 1
            while cursor < finish and source[cursor] != 0x0A:
                cursor += 1
            if cursor >= finish:
                return None
        else:
            break
    if not _control_separator(source, start, cursor):
        return None
    if not _keyword(source, cursor, spelling):
        return None
    return cursor


def _syntax_trivia(source: bytes, start: int, end: int) -> bool:
    if not 0 <= start <= end <= len(source):
        return False
    cursor = start
    while cursor < end:
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0A):
            cursor += 1
        elif byte == 0x0D and cursor + 1 < end and source[cursor + 1] == 0x0A:
            cursor += 2
        elif byte == 0x23:
            cursor += 1
            while cursor < end and source[cursor] != 0x0A:
                cursor += 1
            if cursor == end:
                return False
        else:
            return False
    return True


def _return_shape(source: bytes, raw: dict[str, Any], children: list[dict[str, Any]]) -> bool:
    start, end = _span(raw, "Return", len(source))
    if raw.get("kind") != "Return" or not _empty_metadata(raw) or len(children) > 1:
        return False
    token_end = start + len(b"return")
    if not _keyword(source, start, b"return") or token_end > end:
        return False
    if not children:
        return end == token_end
    value_start, value_end = _span(children[0], "Return value", len(source))
    return token_end <= value_start <= value_end == end and _syntax_trivia(source, token_end, value_start)


def _chain_fact(
    tree: _Tree, raw: dict[str, Any], chain_plan: dict[int, Any] | None,
) -> ChainFact | None:
    if chain_plan is None:
        return None
    candidate_index = tree.index_by_identity[id(raw)]
    fact = chain_plan.get(id(raw))
    if fact is None:
        # The current validator stores facts by preorder node index.
        fact = chain_plan.get(candidate_index)
    if fact is None:
        return None
    try:
        return ChainFact(
            id(raw), str(raw.get("kind")), int(fact.node_index), int(fact.start_byte), int(fact.end_byte),
            tuple(fact.condition_range), tuple(fact.then_range),
            None if fact.else_range is None else tuple(fact.else_range),
            fact.else_location, fact.linked_node_index,
            tuple(fact.final_end_range), bool(fact.explicit_else),
        )
    except (AttributeError, TypeError, ValueError) as error:
        raise ReturnWhileProjectionError("If-chain fact has an unsupported shape") from error


def _if_end_member(
    source: bytes,
    tree: _Tree,
    raw: dict[str, Any],
    chain_plan: dict[int, Any] | None,
) -> tuple[bool, bool, int | None, ChainFact | None]:
    """Return validity, authored else/link, exact marker byte, immutable chain fact."""
    kind = raw.get("kind")
    start, end = _span(raw, f"{kind}", len(source))
    children = raw.get("children")
    end_span = raw.get("end_span")
    if (
        kind not in {"If", "Unless"}
        or not _empty_metadata({key: value for key, value in raw.items() if key != "end_span"})
        or not isinstance(children, list) or len(children) != 3
        or not isinstance(end_span, list) or len(end_span) != 2
        or any(type(value) is not int for value in end_span)
        or end_span[1] != end or end_span[1] - end_span[0] != 3
        or source[end_span[0]:end_span[1]] != b"end"
        or not _keyword(source, end_span[0], b"end")
    ):
        return False, False, None, None

    fact = _chain_fact(tree, raw, chain_plan) if kind == "If" else None
    opener_matches = _keyword(source, start, b"if" if kind == "If" else b"unless")
    authenticated_elsif = (
        kind == "If" and fact is not None and fact.start_byte == start
        and _keyword(source, start, b"elsif")
    )
    if not opener_matches and not authenticated_elsif:
        return False, False, None, fact
    condition = _span(children[0], f"{kind} condition", len(source))
    then_body = _span(children[1], f"{kind} then body", len(source))
    branch = _span(children[2], f"{kind} branch", len(source))
    if fact is not None:
        if (
            tree.index_by_identity[id(raw)] != fact.node_index
            or (start, end) != (fact.start_byte, fact.end_byte)
            or condition != fact.condition_range
            or then_body != fact.then_range
            or tuple(end_span) != fact.final_end_range
            or not _control_separator(source, condition[1], then_body[0])
        ):
            return False, False, None, fact
        if fact.linked_node_index is not None:
            linked_index = fact.linked_node_index
            if (
                linked_index < 0 or linked_index >= len(tree.nodes)
                or children[2] is not tree.nodes[linked_index]
                or branch != fact.else_range
                or fact.else_location is None
                or branch[0] != fact.else_location
                or not _control_separator(source, then_body[1], fact.else_location)
                or not _keyword(source, fact.else_location, b"elsif")
            ):
                return False, False, None, fact
            return True, True, fact.else_location, fact
        if fact.explicit_else:
            marker = fact.else_location
            if (
                fact.else_range is None or branch != fact.else_range or marker is None
                or not _keyword(source, marker, b"else")
                or not _control_separator(source, then_body[1], marker)
                or not _control_separator(source, marker + 4, branch[0])
                or not _control_separator(source, branch[1], end_span[0])
            ):
                return False, False, None, fact
            return True, True, marker, fact
        if (
            fact.else_location is not None or fact.else_range is not None
            or children[2].get("kind") != "Nop" or children[2].get("children") != []
            or branch != (end_span[0], end_span[0])
            or not _control_separator(source, then_body[1], end_span[0])
        ):
            return False, False, None, fact
        return True, False, None, fact

    if not _control_separator(source, condition[1], then_body[0]):
        return False, False, None, None
    if children[2].get("kind") == "Nop":
        valid = (
            children[2].get("children") == []
            and branch == (end_span[0], end_span[0])
            and _control_separator(source, then_body[1], end_span[0])
        )
        return valid, False, None, None

    marker = _next_control_keyword(source, then_body[1], branch[0], b"else")
    if marker is None:
        return False, False, None, None
    if (
        not _control_separator(source, marker + 4, branch[0])
        or not _control_separator(source, branch[1], end_span[0])
    ):
        return False, False, None, None
    return True, True, marker, None


def _method_owner(source: bytes, tree: _Tree, body_index: int) -> bool:
    method_index = tree.parents[body_index]
    if method_index < 0:
        return False
    method = tree.nodes[method_index]
    if method.get("kind") != "MethodDef":
        return False
    method_children = method.get("children")
    if not isinstance(method_children, list) or len(method_children) not in {2, 3}:
        return False
    name = method.get("name")
    name_span = method.get("name_span")
    method_start, method_end = tree.spans[method_index]
    end_span = method.get("end_span")
    if (
        not isinstance(name, str) or not name
        or not isinstance(name_span, list) or len(name_span) != 2
        or any(type(value) is not int for value in name_span)
        or not method_start <= name_span[0] < name_span[1] <= method_end
        or source[name_span[0]:name_span[1]].decode("utf-8", "strict") != name
        or not _keyword(source, method_start, b"def")
        or not isinstance(end_span, list) or len(end_span) != 2
        or end_span[1] != method_end or source[end_span[0]:end_span[1]] != b"end"
        or not _keyword(source, end_span[0], b"end")
    ):
        return False
    if any(
        method.get(key) is not None
        for key in _EMPTY_FIELDS
        if key not in {"name", "name_span", "end_span"}
    ):
        return False
    if any(method.get(flag) is not False for flag in ("path_is_absolute", "is_struct", "is_abstract")):
        return False
    if method.get("block_parameters", []) != [] or set(method) - (_NODE_KEYS):
        return False

    if len(method_children) == 2:
        signature, body = method_children
        receiver_ok = True
    else:
        receiver, signature, body = method_children
        receiver_span = _span(receiver, "Method self receiver", len(source))
        receiver_name = receiver.get("value")
        receiver_ok = (
            receiver.get("kind") == "MethodSelfReceiver"
            and receiver_name == "self"
            and source[receiver_span[0]:receiver_span[1]] == b"self"
            and _keyword(source, receiver_span[0], b"self")
            and receiver_span[1] <= name_span[0]
            and source[receiver_span[1]:name_span[0]].count(b".") == 1
        )
    if (
        not receiver_ok or signature.get("kind") != "MethodSignature"
        or body.get("kind") != "MethodBody" or body is not tree.nodes[body_index]
        or body.get("children") is None or len(body["children"]) != 1
        or method_children[-1] is not body
        or not (method_start <= _span(signature, "MethodSignature", len(source))[0]
                <= _span(signature, "MethodSignature", len(source))[1] <= method_end)
    ):
        return False
    body_span = tree.spans[body_index]
    body_child_index = tree.index_by_identity.get(id(body["children"][0]), -1)
    if (
        body_child_index < 0
        or body_span != tree.spans[body_child_index]
        or not _control_separator(source, body_span[1], end_span[0], require_break=False)
    ):
        return False
    signature_index = tree.index_by_identity.get(id(signature), -1)
    if signature_index < 0 or tree.parents[signature_index] != method_index:
        return False
    body_member_index = method_index
    parent_index = tree.parents[method_index]
    if parent_index >= 0 and tree.nodes[parent_index].get("kind") == "VisibilityModifier":
        wrapper = tree.nodes[parent_index]
        if (
            wrapper.get("children") != [method]
            or wrapper.get("visibility") not in {"Private", "Protected"}
        ):
            return False
        body_member_index = parent_index
    nominal_index = tree.parents[body_member_index]
    if nominal_index < 0 or tree.nodes[nominal_index].get("kind") != "NominalBody":
        return False
    nominal_body = tree.nodes[nominal_index]
    nominal_members = nominal_body.get("children")
    if (
        not isinstance(nominal_members, list)
        or sum(member is tree.nodes[body_member_index] for member in nominal_members) != 1
    ):
        return False
    owner_index = tree.parents[nominal_index]
    return (
        owner_index >= 0
        and tree.nodes[owner_index].get("kind") in {"ClassDef", "ModuleDef"}
        and bool(tree.nodes[owner_index].get("children"))
        and tree.nodes[owner_index]["children"][-1] is nominal_body
    )


def _route_for_return(
    source: bytes,
    tree: _Tree,
    return_index: int,
    chain_plan: dict[int, Any] | None,
) -> tuple[bool, set[int], dict[int, ChainFact]]:
    raw = tree.nodes[return_index]
    children = raw.get("children")
    if not isinstance(children, list) or not _return_shape(source, raw, children):
        return False, set(), {}
    current = return_index
    saw_while = False
    controls: set[int] = set()
    chain_facts: dict[int, ChainFact] = {}
    for _ in range(MAX_ANCESTRY):
        parent_index = tree.parents[current]
        if parent_index < 0:
            return False, set(), {}
        parent = tree.nodes[parent_index]
        child = tree.nodes[current]
        slot = tree.slots[current]
        parent_children = parent.get("children")
        if (
            not isinstance(parent_children, list) or slot < 0 or slot >= len(parent_children)
            or parent_children[slot] is not child
        ):
            return False, set(), {}
        kind = parent.get("kind")
        if kind == "Expressions":
            if not _expression_statement_sequence(source, tree, parent_children):
                return False, set(), {}
        elif kind in {"If", "Unless"}:
            valid, _has_else, _marker, fact = _if_end_member(source, tree, parent, chain_plan)
            if not valid or slot not in {1, 2}:
                return False, set(), {}
            controls.add(id(parent))
            if fact is not None:
                chain_facts[id(parent)] = fact
        elif kind == "While":
            if slot != 1 or len(parent_children) != 2:
                return False, set(), {}
            saw_while = True
        elif kind == "MethodBody":
            if not saw_while or slot != 0 or len(parent_children) != 1:
                return False, set(), {}
            return _method_owner(source, tree, parent_index), controls, chain_facts
        else:
            # Conditions, assignments, calls, callback/function bodies, and
            # unmeasured edges are intentionally not Return-bearing routes.
            return False, set(), {}
        current = parent_index
    return False, set(), {}


def _expression_statement_sequence(
    source: bytes,
    tree: _Tree,
    children: list[dict[str, Any]],
) -> bool:
    """Authenticate statement separators only on a Return-bearing route."""
    if len(children) < 2:
        return False
    previous_end: int | None = None
    for child in children:
        child_index = tree.index_by_identity.get(id(child))
        if child_index is None:
            return False
        start, end = tree.spans[child_index]
        if previous_end is not None and not _control_separator(source, previous_end, start):
            return False
        previous_end = end
    return True


def _ordinary_value_child_slots(raw: dict[str, Any]) -> tuple[int, ...]:
    """Return only measured expression/statement value edges for composition."""
    kind = raw.get("kind")
    children = raw.get("children")
    if not isinstance(children, list) or any(type(child) is not dict for child in children):
        return ()
    count = len(children)
    if kind == "While":
        return (0, 1) if count == 2 else ()
    if kind in {"If", "Unless"}:
        return (0, 1, 2) if count == 3 else ()
    if kind == "Expressions":
        return tuple(range(count))
    if kind == "ExpressionsParen":
        return (0,) if count == 1 else ()
    if kind in {"Assign", "OpAssign"}:
        return (1,) if count == 2 else ()
    if kind == "Return":
        return (0,) if count == 1 else ()
    if kind != "Call":
        return ()

    form = raw.get("call_form")
    name = raw.get("name")
    if type(form) is not str or type(name) is not str:
        return ()
    if form == "IndexRead":
        return (0, 1) if name == "[]" and count == 2 else ()
    if form == "Operator":
        if count == 1 and name in {"+", "-"}:
            return (0,)
        if count == 2 and name in _BINARY_OPERATOR_NAMES:
            return (0, 1)
        return ()
    if form in {"Implicit", "ImplicitArguments", "ParenthesizedDirect"}:
        return tuple(range(count))
    if form in {"Receiver", "ReceiverParenthesized"} and count >= 1:
        return tuple(range(count))
    return ()


def _index_read_membership(tree: _Tree, while_indices: set[int]) -> set[int]:
    """Collect exact IndexRead identities beneath authenticated While frames."""
    granted: set[int] = set()
    visited: set[int] = set()
    pending = list(while_indices)
    while pending:
        index = pending.pop()
        if index in visited:
            continue
        if not 0 <= index < len(tree.nodes):
            raise ReturnWhileProjectionError("authorized While frame disappeared from its complete root")
        visited.add(index)
        raw = tree.nodes[index]
        if (
            raw.get("kind") == "Call"
            and raw.get("call_form") == "IndexRead"
            and raw.get("name") == "[]"
            and len(raw.get("children", [])) == 2
        ):
            granted.add(id(raw))
        for slot in reversed(_ordinary_value_child_slots(raw)):
            child_index = tree.index_by_identity.get(id(raw["children"][slot]))
            if child_index is None or tree.parents[child_index] != index or tree.slots[child_index] != slot:
                raise ReturnWhileProjectionError("ordinary expression edge differs from the complete-root topology")
            pending.append(child_index)
    return granted


def _freeze_chain_fact(identity: int, fact: ChainFact) -> ChainFact:
    return ChainFact(
        identity, fact.kind, fact.node_index, fact.start_byte, fact.end_byte,
        tuple(fact.condition_range), tuple(fact.then_range),
        None if fact.else_range is None else tuple(fact.else_range),
        fact.else_location, fact.linked_node_index,
        tuple(fact.final_end_range), fact.explicit_else,
    )


def _chain_closure(
    tree: _Tree,
    chain_plan: dict[int, Any] | None,
    authorized: set[int],
) -> dict[int, ChainFact]:
    if not authorized or chain_plan is None:
        return {}
    by_index: dict[int, tuple[int, ChainFact]] = {}
    for index, raw in enumerate(tree.nodes):
        if raw.get("kind") != "If":
            continue
        fact = _chain_fact(tree, raw, chain_plan)
        if fact is not None:
            by_index[index] = (id(raw), fact)
    adjacency: dict[int, set[int]] = {}
    for index, (_identity, fact) in by_index.items():
        adjacency.setdefault(index, set())
        if fact.linked_node_index is not None:
            adjacency.setdefault(index, set()).add(fact.linked_node_index)
            adjacency.setdefault(fact.linked_node_index, set()).add(index)
    authorized_indexes = {
        by_index_index
        for by_index_index, (identity, _fact) in by_index.items()
        if identity in authorized
    }
    pending = list(authorized_indexes)
    reached = set(authorized_indexes)
    while pending:
        index = pending.pop()
        for neighbor in adjacency.get(index, ()):
            if neighbor not in reached:
                reached.add(neighbor)
                pending.append(neighbor)
    return {
        identity: _freeze_chain_fact(identity, fact)
        for index, (identity, fact) in by_index.items()
        if index in reached
    }


def validate_profile(
    selector: str | None,
    profile: str,
    def_field_schema: str,
    ast_field_schema: str,
    other_selectors: dict[str, str | None] | None = None,
) -> bool:
    if selector not in {None, SELECTOR, RETURN_WHILE_INDEX_READ_SELECTOR}:
        raise ReturnWhileProjectionError(f"unknown Return/While projection schema: {selector}")
    if selector is None:
        return False
    enabled = sorted(
        name for name, value in (other_selectors or {}).items()
        if value is not None
    )
    if enabled:
        raise ReturnWhileProjectionError(
            f"{selector} refuses unrelated projection selectors: {enabled}"
        )
    if (
        profile != "source-span"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
    ):
        raise ReturnWhileProjectionError(
            f"{selector} requires source-span / call-block-full-ast-v1 / generic-types-v2"
        )
    return True


def build_return_while_projection_plan(
    source: bytes,
    root: dict[str, Any],
    *,
    chain_plan: dict[int, Any] | None = None,
    mode: str = SELECTOR,
) -> ReturnWhileProjectionPlan:
    """Authenticate Return grants and freeze facts for one complete raw root."""
    if mode not in {SELECTOR, RETURN_WHILE_INDEX_READ_SELECTOR}:
        raise ReturnWhileProjectionError(f"unknown Return/While projection schema: {mode}")
    tree = _index_tree(source, root)
    source_sha256 = hashlib.sha256(source).hexdigest()
    root_sha256 = _root_sha256(root)
    granted_returns: set[int] = set()
    granted_while_indices: set[int] = set()
    granted_controls: set[int] = set()
    authorized_chain_members: set[int] = set()
    for index, raw in enumerate(tree.nodes):
        if raw.get("kind") != "Return":
            continue
        ancestor = tree.parents[index]
        under_while = False
        depth = 0
        while ancestor >= 0 and depth < MAX_ANCESTRY:
            if tree.nodes[ancestor].get("kind") == "While":
                under_while = True
                break
            ancestor = tree.parents[ancestor]
            depth += 1
        if not under_while:
            continue
        valid, controls, chain_facts = _route_for_return(source, tree, index, chain_plan)
        if not valid:
            raise ReturnWhileProjectionError(
                "Return under While is outside an exact ordinary nominal method statement-body route"
            )
        granted_returns.add(id(raw))
        ancestor = index
        while tree.parents[ancestor] >= 0:
            ancestor = tree.parents[ancestor]
            if tree.nodes[ancestor].get("kind") == "While":
                granted_while_indices.add(ancestor)
        granted_controls.update(controls)
        authorized_chain_members.update(chain_facts)
    granted_index_reads = (
        _index_read_membership(tree, granted_while_indices)
        if mode == RETURN_WHILE_INDEX_READ_SELECTOR else set()
    )
    frozen_chain = _chain_closure(tree, chain_plan, authorized_chain_members)
    controls_by_identity: dict[int, ControlFact] = {}
    for identity in granted_controls:
        raw_index = tree.index_by_identity.get(identity)
        if raw_index is None:
            raise ReturnWhileProjectionError("granted control disappeared from its complete root")
        raw = tree.nodes[raw_index]
        valid, _has_else, marker, chain_fact = _if_end_member(source, tree, raw, chain_plan)
        if not valid:
            raise ReturnWhileProjectionError("granted control no longer matches its source geometry")
        if chain_fact is not None:
            marker = chain_fact.else_location
        marker_token = None
        if marker is not None:
            marker_token = "elsif" if (
                chain_fact is not None and chain_fact.linked_node_index is not None
            ) else "else"
        controls_by_identity[identity] = ControlFact(
            identity, raw["kind"], tree.spans[raw_index][0], tree.spans[raw_index][1],
            marker, marker_token, chain_fact is not None,
        )
    control_facts = tuple(controls_by_identity[key] for key in sorted(controls_by_identity))
    span_facts = tuple(sorted(
        control_facts,
        key=lambda fact: (fact.kind, fact.start_byte, fact.end_byte),
    ))
    control_keys = tuple(
        (fact.kind, fact.start_byte, fact.end_byte)
        for fact in span_facts
    )
    if len(set(control_keys)) != len(control_keys):
        raise ReturnWhileProjectionError("authorized controls do not have unique source spans")
    chain_facts = tuple(frozen_chain[key] for key in sorted(frozen_chain))
    chain_span_facts = tuple(sorted(chain_facts, key=lambda item: (item.start_byte, item.end_byte)))
    chain_span_keys = tuple((item.start_byte, item.end_byte) for item in chain_span_facts)
    if len({start for start, _end in chain_span_keys}) != len(chain_span_keys):
        raise ReturnWhileProjectionError("authorized If-chain members do not have unique source starts")
    return ReturnWhileProjectionPlan(
        mode=mode,
        source_sha256=source_sha256,
        root_identity=id(root),
        _root_lifetime=_BoundRoot(root),
        root_sha256=root_sha256,
        granted_returns=frozenset(granted_returns),
        granted_index_reads=frozenset(granted_index_reads),
        control_keys=control_keys,
        control_span_facts=span_facts,
        control_identities=tuple(item.identity for item in control_facts),
        control_facts=control_facts,
        chain_span_keys=chain_span_keys,
        chain_span_facts=chain_span_facts,
        chain_identities=tuple(item.identity for item in chain_facts),
        chain_facts=chain_facts,
    )
