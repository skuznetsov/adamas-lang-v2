"""Source-ordered Pin temporary names for receiver ampersand-dot projection.

The helper is enabled only by receiver-shorthand-block-projection-v1.
Crystal 1.21.1 allocates these names while it reads source, so the plan is
keyed by candidate arena refs but ordered by authenticated source-byte anchors.
It must never infer names from AST preorder or arena ref order.
"""

from __future__ import annotations

from dataclasses import dataclass
from types import MappingProxyType
from typing import Any, Mapping, Sequence


class BindingPlanError(ValueError):
    """A source-authentic temporary-name event cannot be established."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


@dataclass(frozen=True)
class AllocationEvent:
    offset: int
    end: int
    kind: str
    ref: int
    internal_name: str


EventIdentity = tuple[int, int, str, int]


@dataclass(frozen=True)
class BindingPlan:
    """Per-source-unit Pin names, attached only to authenticated node refs."""

    parameter_names_by_ref: Mapping[int, str]
    parameter_authored_names_by_ref: Mapping[int, str]
    shorthand_names_by_ref: Mapping[int, str]
    receiver_names_by_ref: Mapping[int, str]
    events: tuple[AllocationEvent, ...]

    def parameter_name(self, raw: dict[str, Any]) -> str:
        if raw.get("kind") != "InstanceVariableParameter":
            raise BindingPlanError("wrong_node_kind", "parameter lookup requires an InstanceVariableParameter")
        ref = _ref(raw)
        name = raw.get("name")
        if not isinstance(name, str) or not name:
            raise BindingPlanError("invalid_parameter_anchor", "InstanceVariableParameter has no source name")
        if self.parameter_authored_names_by_ref.get(ref) != name or ref not in self.parameter_names_by_ref:
            raise BindingPlanError(
                "wrong_event_node",
                "parameter ref/name does not identify a source-authentic InstanceVariableParameter",
            )
        return self.parameter_names_by_ref[ref]

    def shorthand_name(self, raw: dict[str, Any]) -> str:
        if raw.get("kind") != "ShorthandBlock":
            raise BindingPlanError("wrong_node_kind", "shorthand lookup requires a ShorthandBlock")
        ref = _ref(raw)
        try:
            return self.shorthand_names_by_ref[ref]
        except KeyError as error:
            raise BindingPlanError("wrong_event_node", "ShorthandBlock has no source-ordered allocation event") from error

    def receiver_name(self, raw: dict[str, Any]) -> str:
        if raw.get("kind") != "ImplicitBlockReceiver":
            raise BindingPlanError("wrong_node_kind", "receiver lookup requires an ImplicitBlockReceiver")
        ref = _ref(raw)
        try:
            return self.receiver_names_by_ref[ref]
        except KeyError as error:
            raise BindingPlanError("receiver_owner_shape", "ImplicitBlockReceiver is not owned by one ShorthandBlock") from error


# This is the exact String spelling arm of Pin's invalid_internal_name? at
# parser.cr:4258-4290 (commit 73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef).
# Its Keyword arm lists the same spellings. The IVar rewrite consumes
# temp_arg_name for every matching InstanceVariableParameter.
_PIN_INVALID_INTERNAL_NAMES = frozenset({
    "begin", "nil", "true", "false", "yield", "with", "abstract",
    "def", "macro", "require", "case", "select", "if", "unless",
    "include", "extend", "class", "struct", "module", "enum", "while",
    "until", "return", "next", "break", "lib", "fun", "alias",
    "pointerof", "sizeof", "offsetof", "instance_sizeof", "typeof",
    "private", "protected", "asm", "out", "self", "in", "end",
    "alignof", "instance_alignof",
})

_FALSE_FLAGS = ("path_is_absolute", "is_struct", "is_abstract")
_COMMON_NODE_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_IVAR_PARAMETER_FIELDS = _COMMON_NODE_FIELDS | frozenset({"name", "name_span"})
_SHORTHAND_CALL_FIELDS = _COMMON_NODE_FIELDS | frozenset({"name", "name_span", "call_form"})


def _fail(code: str, message: str) -> None:
    raise BindingPlanError(code, message)


def _ref(raw: dict[str, Any]) -> int:
    ref = raw.get("ref")
    if type(ref) is not int or ref < 0:
        _fail("invalid_ref", f"{raw.get('kind')} has no non-negative arena ref")
    return ref


def _span(raw: dict[str, Any], source_size: int, field: str = "span") -> tuple[int, int]:
    span = raw.get(field)
    if (
        not isinstance(span, list)
        or len(span) != 2
        or any(type(part) is not int for part in span)
    ):
        _fail("invalid_span", f"{raw.get('kind')} has no valid {field}")
    start, end = span
    if not 0 <= start <= end <= source_size:
        _fail("invalid_span", f"{raw.get('kind')} {field} is outside its source revision")
    return start, end


def _children(raw: dict[str, Any]) -> list[dict[str, Any]]:
    children = raw.get("children")
    if not isinstance(children, list) or any(not isinstance(child, dict) for child in children):
        _fail("invalid_children", f"{raw.get('kind')} children must be an ordered node list")
    return children


def _valid_flags(raw: dict[str, Any]) -> bool:
    return all(raw.get(flag) is False for flag in _FALSE_FLAGS)


def _valid_parameter_identifier_spelling(name: str) -> bool:
    """Mirror SyntaxSourceLayout.valid_identifier_spelling?(name) for params."""
    characters = list(name)
    if not characters:
        return False
    suffix = characters[-1] in {"?", "!"}
    content = characters[:-1] if suffix else characters
    if not content:
        return False

    first = content[0]
    if not (first.islower() or first == "_" or ord(first) > 0x9F):
        return False

    def valid_part(character: str) -> bool:
        codepoint = ord(character)
        return (
            character == "_"
            or 0x41 <= codepoint <= 0x5A
            or 0x61 <= codepoint <= 0x7A
            or 0x30 <= codepoint <= 0x39
            or codepoint > 0x9F
        )

    return all(valid_part(character) for character in content[1:])


def _validate_instance_variable_parameter(
    raw: dict[str, Any], source: bytes,
) -> tuple[int, int, str, bool]:
    if set(raw) != _IVAR_PARAMETER_FIELDS or not _valid_flags(raw):
        _fail("invalid_parameter_anchor", "InstanceVariableParameter has unrelated metadata or non-false flags")
    _children(raw)
    name = raw.get("name")
    name_start, name_end = _span(raw, len(source), "name_span")
    start, end = _span(raw, len(source))
    if (
        not isinstance(name, str)
        or not name
        or not _valid_parameter_identifier_spelling(name)
        or name_start != start
        or name_end <= name_start
        or name_end > end
        or source[name_start:name_end] != ("@" + name).encode("utf-8")
    ):
        _fail("invalid_parameter_anchor", "InstanceVariableParameter name span must own its exact authored @name token")
    return start, name_end, name, name in _PIN_INVALID_INTERNAL_NAMES


def _validate_shorthand_block(
    raw: dict[str, Any], source: bytes,
) -> tuple[int, int, dict[str, Any]]:
    if set(raw) != _COMMON_NODE_FIELDS or not _valid_flags(raw):
        _fail("shorthand_owner_shape", "ShorthandBlock has unrelated metadata or non-false flags")
    children = _children(raw)
    if len(children) != 1:
        _fail("shorthand_owner_shape", "ShorthandBlock must have exactly one body expression")
    start, end = _span(raw, len(source))
    body_start, body_end = _span(children[0], len(source))
    if (
        start + 2 > len(source)
        or source[start:start + 2] != b"&."
        or body_start != start + 1
        or body_end != end
    ):
        _fail("invalid_marker_anchor", "ShorthandBlock must own adjacent '&.' and its dot-starting body span")
    return start, end, children[0]


def _validate_implicit_receiver(raw: dict[str, Any], source: bytes) -> int:
    if set(raw) != _COMMON_NODE_FIELDS or not _valid_flags(raw) or _children(raw):
        _fail("receiver_owner_shape", "ImplicitBlockReceiver must be a metadata-free leaf with false flags")
    start, end = _span(raw, len(source))
    if (
        start != end
        or start == 0
        or start >= len(source)
        or source[start - 1:start + 1] != b"&."
    ):
        _fail("invalid_marker_anchor", "ImplicitBlockReceiver must be a zero-width point at its authored '&.' dot")
    return start


def build_binding_plan(
    source: bytes,
    root: dict[str, Any],
    *,
    event_ledger: Sequence[EventIdentity] | None = None,
) -> BindingPlan:
    """Build the Pin temporary-name ledger from ordered, source-authentic events.

    This walker validates event-bearing syntax and its exact owner edges. The
    normalizer remains responsible for the full candidate schema, all child
    containment, and dense ref accounting.
    """
    if not isinstance(source, bytes) or not isinstance(root, dict):
        _fail("invalid_root", "binding plan requires source bytes and a candidate root node")

    events: list[tuple[int, int, str, int]] = []
    references: set[int] = set()
    authored_parameter_names: dict[int, str] = {}
    consuming_parameter_refs: set[int] = set()
    shorthand_refs: set[int] = set()
    block_bodies: dict[int, dict[str, Any]] = {}
    shorthand_owners: dict[int, int] = {}
    receiver_owners: set[int] = set()

    def visit(
        raw: dict[str, Any],
        parent: dict[str, Any] | None,
        owner_block_ref: int | None,
        forbidden_shorthand_scope: bool,
    ) -> None:
        ref = _ref(raw)
        if ref in references:
            _fail("duplicate_ref", f"candidate node ref {ref} is repeated in the binding-plan tree")
        references.add(ref)
        kind = raw.get("kind")
        if not isinstance(kind, str):
            _fail("invalid_kind", "candidate node is missing a syntax kind")
        children = _children(raw)

        next_owner_ref = owner_block_ref
        next_forbidden_shorthand_scope = (
            forbidden_shorthand_scope or kind in {"MethodSignature", "ParameterDefault"}
        )
        if kind == "InstanceVariableParameter":
            start, end, name, consumes = _validate_instance_variable_parameter(raw, source)
            authored_parameter_names[ref] = name
            if consumes:
                events.append((start, end, "ivar-parameter", ref))
                consuming_parameter_refs.add(ref)
        elif kind == "Call" and raw.get("call_form") == "ReceiverParenthesizedShorthand":
            if (
                set(raw) != _SHORTHAND_CALL_FIELDS
                or not _valid_flags(raw)
                or len(children) != 2
                or children[1].get("kind") != "ShorthandBlock"
            ):
                _fail("shorthand_owner_shape", "receiver shorthand Call must have exactly [receiver, ShorthandBlock]")
            name = raw.get("name")
            name_start, name_end = _span(raw, len(source), "name_span")
            if (
                not isinstance(name, str)
                or not name
                or name_start >= name_end
                or source[name_start:name_end] != name.encode("utf-8")
            ):
                _fail("shorthand_owner_shape", "receiver shorthand Call must own its exact method-name token")
        elif kind == "ShorthandBlock":
            if owner_block_ref is not None:
                _fail("nested_shorthand", "nested ShorthandBlock allocation is outside this projection profile")
            if forbidden_shorthand_scope:
                _fail(
                    "shorthand_context",
                    "ShorthandBlock is outside the body-expression allocation context",
                )
            start, end, body = _validate_shorthand_block(raw, source)
            if (
                parent is None
                or parent.get("kind") != "Call"
                or parent.get("call_form") != "ReceiverParenthesizedShorthand"
            ):
                _fail("shorthand_owner_shape", "ShorthandBlock must be the exact receiver-call owner child")
            parent_children = _children(parent)
            if len(parent_children) != 2 or parent_children[1] is not raw:
                _fail("shorthand_owner_shape", "receiver shorthand Call must own exactly [receiver, ShorthandBlock]")
            parent_start, parent_end = _span(parent, len(source))
            if parent_start > start or parent_end < end:
                _fail("shorthand_owner_shape", "receiver shorthand Call must contain its complete ShorthandBlock")
            block_bodies[ref] = body
            events.append((start, end, "shorthand-block", ref))
            shorthand_refs.add(ref)
            next_owner_ref = ref
        elif kind == "ImplicitBlockReceiver":
            _validate_implicit_receiver(raw, source)
            if owner_block_ref is None:
                _fail("receiver_owner_shape", "ImplicitBlockReceiver is outside its unique ShorthandBlock owner")
            if owner_block_ref in receiver_owners:
                _fail("receiver_owner_shape", "ShorthandBlock contains more than one ImplicitBlockReceiver")
            receiver_owners.add(owner_block_ref)
            shorthand_owners[owner_block_ref] = ref

        for child in children:
            visit(child, raw, next_owner_ref, next_forbidden_shorthand_scope)

    visit(root, None, None, False)

    if set(block_bodies) != set(shorthand_owners):
        missing = sorted(set(block_bodies) - set(shorthand_owners))
        _fail("receiver_owner_shape", f"each ShorthandBlock requires one implicit receiver; missing for refs {missing}")

    events.sort(key=lambda event: (event[0], event[1], event[2], event[3]))
    if event_ledger is not None:
        supplied: list[EventIdentity] = []
        derived_by_ref: dict[int, EventIdentity] = {
            ref: (start, end, kind, ref) for start, end, kind, ref in events
        }
        for item in event_ledger:
            if (
                not isinstance(item, tuple)
                or len(item) != 4
                or type(item[0]) is not int
                or type(item[1]) is not int
                or not isinstance(item[2], str)
                or type(item[3]) is not int
            ):
                _fail("invalid_event_ledger", "event ledger entries must be (start, end, kind, node_ref) tuples")
            start, end, kind, ref = item
            if ref not in references:
                _fail(
                    "wrong_event_node",
                    "allocation event ref does not identify a source-authentic Pin allocation node",
                )
            if (
                (kind == "ivar-parameter" and ref not in consuming_parameter_refs)
                or (kind == "shorthand-block" and ref not in shorthand_refs)
                or kind not in {"ivar-parameter", "shorthand-block"}
            ):
                _fail(
                    "wrong_event_node",
                    "allocation event ref does not identify a source-authentic Pin allocation node",
                )
            identity = (start, end, kind, ref)
            if derived_by_ref.get(ref) != identity:
                _fail(
                    "wrong_event_node",
                    "allocation event ref does not identify a source-authentic Pin allocation node",
                )
            supplied.append(identity)
        derived: list[EventIdentity] = [tuple(event) for event in events]
        if supplied != derived:
            _fail(
                "allocation_ledger_mismatch",
                "explicit allocation event ledger does not match source-ordered tree events",
            )

    seen_offsets: set[int] = set()
    shorthand_names: dict[int, str] = {}
    receiver_names: dict[int, str] = {}
    ordered: list[AllocationEvent] = []
    parameter_names: dict[int, str] = dict(authored_parameter_names)
    for index, (start, end, kind, ref) in enumerate(events):
        if start in seen_offsets:
            _fail("duplicate_event_anchor", f"two Pin temporary-name events share source byte {start}")
        seen_offsets.add(start)
        internal_name = f"__arg{index}"
        ordered.append(AllocationEvent(start, end, kind, ref, internal_name))
        if kind == "ivar-parameter":
            parameter_names[ref] = internal_name
        elif kind == "shorthand-block":
            shorthand_names[ref] = internal_name
            receiver_names[shorthand_owners[ref]] = internal_name
        else:
            _fail("unsupported_event_kind", f"unrepresented Pin allocator event kind {kind!r}")

    return BindingPlan(
        MappingProxyType(parameter_names),
        MappingProxyType(authored_parameter_names),
        MappingProxyType(shorthand_names),
        MappingProxyType(receiver_names),
        tuple(ordered),
    )
