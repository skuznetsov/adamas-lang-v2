"""Source-authentic owner checks for the isolated shorthand-block projection."""

from __future__ import annotations

from dataclasses import dataclass
import importlib.util
from pathlib import Path
import sys
from typing import Any


class ShorthandProjectionError(ValueError):
    """A shorthand block cannot be bound to its source owner and receiver."""


@dataclass(frozen=True)
class ShorthandProjectionPlan:
    binding_plan: Any
    blocks_by_ref: dict[int, dict[str, Any]]
    owner_calls_by_ref: dict[int, dict[str, Any]]
    body_spine_owner_by_ref: dict[int, int]
    implicit_receivers_by_ref: dict[int, dict[str, Any]]
    block_body_by_ref: dict[int, dict[str, Any]]
    owner_by_block_ref: dict[int, dict[str, Any]]
    floor_division_ancestor_refs: frozenset[int]
    transparent_method_body_group_refs: frozenset[int]
    candidate_ref_ids: frozenset[int]

    def is_shorthand_owner(self, raw: dict[str, Any]) -> bool:
        return raw.get("ref") in self.owner_calls_by_ref

    def is_body_spine(self, raw: dict[str, Any]) -> bool:
        return raw.get("ref") in self.body_spine_owner_by_ref

    def is_implicit_receiver(self, raw: dict[str, Any]) -> bool:
        return raw.get("ref") in self.implicit_receivers_by_ref

    def is_block(self, raw: dict[str, Any]) -> bool:
        return raw.get("ref") in self.blocks_by_ref

    def block_for_spine(self, raw: dict[str, Any]) -> dict[str, Any]:
        try:
            return self.blocks_by_ref[self.body_spine_owner_by_ref[raw["ref"]]]
        except (KeyError, TypeError) as error:
            raise ShorthandProjectionError("node is outside the authenticated shorthand receiver spine") from error

    def owner_for_block(self, raw: dict[str, Any]) -> dict[str, Any]:
        try:
            return self.owner_by_block_ref[raw["ref"]]
        except (KeyError, TypeError) as error:
            raise ShorthandProjectionError("ShorthandBlock has no authenticated owner Call") from error

    def projected_body_span(self, raw: dict[str, Any]) -> tuple[int, int]:
        span = raw.get("span")
        if not isinstance(span, list) or len(span) != 2:
            raise ShorthandProjectionError("candidate node has no source span")
        return (span[0] + 1, span[1]) if self.is_body_spine(raw) else (span[0], span[1])

    def is_floor_division_ancestor(self, raw: dict[str, Any]) -> bool:
        return raw.get("ref") in self.floor_division_ancestor_refs

    def is_transparent_method_body_group(self, raw: dict[str, Any]) -> bool:
        return raw.get("ref") in self.transparent_method_body_group_refs


def _load_binding_plan_module() -> Any:
    module_name = "_adamas_source_span_shorthand_binding_plan"
    module = sys.modules.get(module_name)
    if module is not None:
        return module
    helper_path = Path(__file__).with_name("source_span_shorthand_binding_plan.py")
    spec = importlib.util.spec_from_file_location(module_name, helper_path)
    if spec is None or spec.loader is None:
        raise ShorthandProjectionError("cannot load the source-ordered shorthand binding planner")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    return module


def _span(raw: dict[str, Any], size: int) -> tuple[int, int]:
    span = raw.get("span")
    if not isinstance(span, list) or len(span) != 2 or any(type(part) is not int for part in span):
        raise ShorthandProjectionError(f"{raw.get('kind')} has no valid source span")
    start, end = span
    if not 0 <= start <= end <= size:
        raise ShorthandProjectionError(f"{raw.get('kind')} span is outside the source revision")
    return start, end


def _children(raw: dict[str, Any]) -> list[dict[str, Any]]:
    children = raw.get("children")
    if not isinstance(children, list) or any(not isinstance(child, dict) for child in children):
        raise ShorthandProjectionError(f"{raw.get('kind')} children must be an ordered node list")
    return children


def _exact_fields(raw: dict[str, Any], expected: set[str]) -> bool:
    return (
        set(raw) == expected
        and raw.get("path_is_absolute") is False
        and raw.get("is_struct") is False
        and raw.get("is_abstract") is False
    )


_COMMON = {"ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children"}
_OWNER_CALL_FIELDS = _COMMON | {"name", "name_span", "call_form"}
_PIN_DEDICATED_SUFFIX_NAMES = frozenset({"is_a?", "as", "as?", "responds_to?", "nil?"})
_SHORTHAND_BINARY_OPERATOR_NAMES = frozenset({
    "+", "-", "*", "//", "&", "<<", "<", "<=", ">", ">=", "==", "!=",
})


def _parent_index(root: dict[str, Any], source_size: int) -> tuple[dict[int, dict[str, Any]], dict[int, tuple[int, int]]]:
    nodes: dict[int, dict[str, Any]] = {}
    parents: dict[int, tuple[int, int]] = {}

    def visit(raw: dict[str, Any], parent_ref: int | None, slot: int) -> None:
        ref = raw.get("ref")
        if type(ref) is not int or ref < 0 or ref in nodes:
            raise ShorthandProjectionError("candidate tree must have unique non-negative arena refs")
        nodes[ref] = raw
        _span(raw, source_size)
        if parent_ref is not None:
            parents[ref] = (parent_ref, slot)
        for index, child in enumerate(_children(raw)):
            visit(child, ref, index)

    if not isinstance(root, dict):
        raise ShorthandProjectionError("candidate root must be an object")
    visit(root, None, 0)
    if set(nodes) != set(range(len(nodes))):
        raise ShorthandProjectionError("candidate arena refs must be dense from zero")
    return nodes, parents


def _skip_horizontal(source: bytes, cursor: int, end: int) -> int:
    while cursor < end and source[cursor] in (0x20, 0x09):
        cursor += 1
    return cursor


def _skip_syntax_trivia(source: bytes, start: int, end: int) -> int | None:
    if not 0 <= start <= end <= len(source):
        return None
    cursor = start
    while cursor < end:
        byte = source[cursor]
        if byte in (0x20, 0x09, 0x0A):
            cursor += 1
        elif byte == 0x0D:
            if cursor + 1 >= end or source[cursor + 1] != 0x0A:
                return None
            cursor += 2
        elif byte == 0x23:
            cursor += 1
            while cursor < end and source[cursor] != 0x0A:
                cursor += 1
            if cursor == end and end < len(source):
                return None
        else:
            return cursor
    return cursor


def _validate_parenthesized_expression(
    source: bytes,
    parent: dict[str, Any],
    child: dict[str, Any],
) -> None:
    if not _exact_fields(parent, _COMMON) or len(_children(parent)) != 1 or _children(parent)[0] is not child:
        raise ShorthandProjectionError("ExpressionsParen must own exactly one metadata-free expression")
    start, end = _span(parent, len(source))
    child_start, child_end = _span(child, len(source))
    if (
        start >= child_start
        or child_start >= child_end
        or child_end >= end
        or source[start:start + 1] != b"("
        or source[end - 1:end] != b")"
        or _skip_horizontal(source, start + 1, child_start) != child_start
        or _skip_horizontal(source, child_end, end - 1) != end - 1
    ):
        raise ShorthandProjectionError(
            "ExpressionsParen must own exact delimiters with only horizontal trivia outside its child"
        )


def _validate_boolean_ancestor(
    source: bytes,
    parent: dict[str, Any],
    slot: int,
    child: dict[str, Any],
    operator: bytes,
) -> None:
    children = _children(parent)
    if (
        not _exact_fields(parent, _COMMON)
        or len(children) != 2
        or slot not in (0, 1)
        or children[slot] is not child
    ):
        raise ShorthandProjectionError("And/Or must own exactly two metadata-free ordered operands")
    left_start, left_end = _span(children[0], len(source))
    right_start, right_end = _span(children[1], len(source))
    start, end = _span(parent, len(source))
    operator_start = _skip_horizontal(source, left_end, right_start)
    if operator_start is None:
        raise ShorthandProjectionError(f"{parent.get('kind')} has invalid trivia before its operator")
    operator_end = operator_start + len(operator)
    if (
        left_start >= left_end
        or right_start >= right_end
        or left_end > right_start
        or (start, end) != (left_start, right_end)
        or operator_end > right_start
        or source[operator_start:operator_end] != operator
        or (
            _skip_horizontal if operator == b"||" else _skip_syntax_trivia
        )(source, operator_end, right_start) != right_start
    ):
        raise ShorthandProjectionError(
            f"{parent.get('kind')} must own its exact {operator.decode('ascii')} token and ordered operands"
        )


def _operator_token_span(
    source: bytes,
    name: str,
    call_span: tuple[int, int],
    left_span: tuple[int, int],
    right_span: tuple[int, int],
) -> tuple[int, int]:
    token = name.encode("ascii") if name in _SHORTHAND_BINARY_OPERATOR_NAMES else b""
    if not token or call_span != (left_span[0], right_span[1]) or left_span[1] > right_span[0]:
        raise ShorthandProjectionError("Operator Call is outside the admitted binary shorthand corridor")
    candidates: list[tuple[int, int]] = []
    for start in range(left_span[1], right_span[0] - len(token) + 1):
        end = start + len(token)
        if (
            source[start:end] == token
            and _skip_horizontal(source, left_span[1], start) == start
            and _skip_horizontal(source, end, right_span[0]) == right_span[0]
        ):
            candidates.append((start, end))
    if len(candidates) != 1:
        raise ShorthandProjectionError("Operator Call must own one exact source token between its operands")
    return candidates[0]


def _validate_binary_operator_ancestor(
    source: bytes,
    parent: dict[str, Any],
    slot: int,
    child: dict[str, Any],
) -> bool:
    children = _children(parent)
    expected_fields = _COMMON | {"name", "call_form"}
    if "name_span" in parent:
        expected_fields = expected_fields | {"name_span"}
    if (
        not _exact_fields(parent, expected_fields)
        or parent.get("call_form") != "Operator"
        or parent.get("name") not in _SHORTHAND_BINARY_OPERATOR_NAMES
        or len(children) != 2
        or slot not in (0, 1)
        or children[slot] is not child
    ):
        raise ShorthandProjectionError("binary Operator Call must own exactly two admitted ordered operands")
    left_span = _span(children[0], len(source))
    right_span = _span(children[1], len(source))
    call_span = _span(parent, len(source))
    token_span = _operator_token_span(source, parent["name"], call_span, left_span, right_span)
    if "name_span" in parent:
        name_span = parent["name_span"]
        if (
            not isinstance(name_span, list)
            or len(name_span) != 2
            or any(type(part) is not int for part in name_span)
            or tuple(name_span) != token_span
        ):
            raise ShorthandProjectionError("Operator Call name_span differs from its exact source token")
    return parent["name"] == "//"


def _validate_implicit_receiver(raw: dict[str, Any], source: bytes) -> int:
    if not _exact_fields(raw, _COMMON) or _children(raw):
        raise ShorthandProjectionError("ImplicitBlockReceiver must be a metadata-free leaf with false flags")
    start, end = _span(raw, len(source))
    if start != end or start == 0 or source[start - 1:start + 1] != b"&.":
        raise ShorthandProjectionError("ImplicitBlockReceiver must be a zero-width point at its authored '&.' dot")
    return start


def _validate_owner_call(source: bytes, call: dict[str, Any], block: dict[str, Any]) -> None:
    call_children = _children(call)
    block_children = _children(block)
    if (
        not _exact_fields(call, _OWNER_CALL_FIELDS)
        or call.get("call_form") != "ReceiverParenthesizedShorthand"
        or len(call_children) != 2
        or call_children[1] is not block
        or not _exact_fields(block, _COMMON)
        or len(block_children) != 1
    ):
        raise ShorthandProjectionError("ReceiverParenthesizedShorthand must own exactly [receiver, ShorthandBlock]")
    call_start, call_end = _span(call, len(source))
    receiver_start, receiver_end = _span(call_children[0], len(source))
    block_start, block_end = _span(block, len(source))
    body_start, body_end = _span(block_children[0], len(source))
    name = call.get("name")
    name_span = call.get("name_span")
    if (
        not isinstance(name, str)
        or not isinstance(name_span, list)
        or len(name_span) != 2
        or any(type(part) is not int for part in name_span)
    ):
        raise ShorthandProjectionError("receiver shorthand owner must carry one exact source name")
    name_start, name_end = name_span
    if (
        call_start != receiver_start
        or not call_start <= name_start < name_end <= block_start
        or source[name_start:name_end] != name.encode("utf-8")
        or block_start + 2 > len(source)
        or source[block_start:block_start + 2] != b"&."
        or body_start != block_start + 1
        or body_end != block_end
        or call_end != block_end + 1
        or source[block_end:call_end] != b")"
    ):
        raise ShorthandProjectionError("shorthand owner names, marker, body, and closing parenthesis must own exact bytes")
    dot = _skip_horizontal(source, receiver_end, name_start)
    if dot >= name_start or source[dot:dot + 1] != b"." or _skip_horizontal(source, dot + 1, name_start) != name_start:
        raise ShorthandProjectionError("shorthand receiver method must own one direct source dot before its name")
    opening = _skip_horizontal(source, name_end, block_start)
    if opening + 1 != block_start or source[opening:opening + 1] != b"(":
        raise ShorthandProjectionError("shorthand marker must immediately follow the receiver call opening parenthesis")


def _validate_body_corridor(
    source: bytes,
    nodes: dict[int, dict[str, Any]],
    parents: dict[int, tuple[int, int]],
    owner_call: dict[str, Any],
) -> tuple[set[int], set[int]]:
    current = owner_call
    seen: set[int] = set()
    floor_division_ancestors: set[int] = set()
    transparent_method_body_groups: set[int] = set()
    while True:
        current_ref = current["ref"]
        if current_ref in seen:
            raise ShorthandProjectionError("candidate parent chain contains a cycle")
        seen.add(current_ref)
        edge = parents.get(current_ref)
        if edge is None:
            raise ShorthandProjectionError("shorthand owner has no direct MethodBody ancestor")
        parent_ref, slot = edge
        parent = nodes[parent_ref]
        kind = parent.get("kind")
        children = _children(parent)
        if kind == "MethodBody":
            if slot != 0:
                raise ShorthandProjectionError("shorthand owner must be a direct MethodBody expression")
            method_edge = parents.get(parent_ref)
            if method_edge is None:
                raise ShorthandProjectionError("MethodBody has no owning MethodDef")
            method_ref, body_slot = method_edge
            method = nodes[method_ref]
            method_children = _children(method)
            expected_body_slot = 2 if method_children and method_children[0].get("kind") == "MethodSelfReceiver" else 1
            if method.get("kind") != "MethodDef" or body_slot != expected_body_slot or method_children[body_slot] is not parent:
                raise ShorthandProjectionError("shorthand owner MethodBody is not in its exact MethodDef body slot")
            return floor_division_ancestors, transparent_method_body_groups
        if kind == "Expressions":
            if not 0 <= slot < len(children) or children[slot] is not current:
                raise ShorthandProjectionError("shorthand owner must be an ordered Expressions child")
        elif kind == "ExpressionsParen":
            _validate_parenthesized_expression(source, parent, current)
            group_edge = parents.get(parent_ref)
            if group_edge is not None:
                group_parent_ref, group_slot = group_edge
                group_parent = nodes[group_parent_ref]
                current_kind = current.get("kind")
                current_is_admitted_binary = (
                    current_kind == "Call"
                    and current.get("call_form") == "Operator"
                    and current.get("name") in _SHORTHAND_BINARY_OPERATOR_NAMES
                    and len(_children(current)) == 2
                )
                if (
                    group_parent.get("kind") == "MethodBody"
                    and group_slot == 0
                    and (current_is_admitted_binary or current_kind in {"And", "Or"})
                ):
                    transparent_method_body_groups.add(parent_ref)
        elif kind in {"And", "Or"}:
            _validate_boolean_ancestor(
                source, parent, slot, current, b"&&" if kind == "And" else b"||",
            )
        elif kind == "Call" and parent.get("call_form") == "Operator":
            if _validate_binary_operator_ancestor(source, parent, slot, current):
                floor_division_ancestors.add(parent_ref)
        elif kind == "Call":
            if slot != 0 or parent.get("call_form") not in {
                "Receiver", "ReceiverParenthesized", "ReceiverParenthesizedShorthand",
            }:
                raise ShorthandProjectionError("shorthand ownership cannot pass through a call argument or unsupported CallForm")
        elif kind in {"NilPredicate", "NilableCast"}:
            if slot != 0:
                raise ShorthandProjectionError("shorthand ownership cannot pass through a special-call non-receiver child")
        elif kind == "Assign":
            if slot != 1:
                raise ShorthandProjectionError("shorthand ownership is admitted only in a local assignment value")
        else:
            raise ShorthandProjectionError(f"shorthand owner is outside the direct method-body receiver corridor at {kind}")
        current = parent


def _validate_special_suffix(source: bytes, raw: dict[str, Any], marker_dot: int) -> None:
    start, end = _span(raw, len(source))
    if start != marker_dot:
        raise ShorthandProjectionError("shorthand body suffix must retain its authored dot-starting candidate span")
    kind = raw.get("kind")
    if kind == "NilPredicate":
        suffix = source[marker_dot + 1:end]
        if suffix not in {b"nil?", b"nil?()"}:
            raise ShorthandProjectionError("shorthand nil? suffix must own exactly its token and optional adjacent empty call")
        if end < len(source) and (
            source[end] == 0x28
            or source[end] in b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_?!"
            or source[end] >= 0x80
        ):
            raise ShorthandProjectionError("shorthand nil? suffix must end at its complete keyword boundary")
        children = _children(raw)
        if len(children) != 1:
            raise ShorthandProjectionError("shorthand NilPredicate must own exactly one receiver child")
    elif kind == "NilableCast":
        children = _children(raw)
        if len(children) != 2:
            raise ShorthandProjectionError("shorthand NilableCast must own one receiver and one target")
        target_start, target_end = _span(children[1], len(source))
        if (
            source[marker_dot + 1:marker_dot + 4] != b"as?"
            or source[marker_dot + 4:target_start] != b"("
            or target_end >= end
            or source[target_end:end] != b")"
        ):
            raise ShorthandProjectionError("shorthand as? suffix must own its exact keyword, target, and closing parenthesis")
        if end < len(source) and (
            source[end] == 0x28
            or source[end] in b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_?!"
            or source[end] >= 0x80
        ):
            raise ShorthandProjectionError("shorthand as? suffix must end at its complete keyword boundary")
    else:
        raise ShorthandProjectionError(f"unsupported shorthand special suffix {kind}")


def _validate_body_spine(
    source: bytes,
    block: dict[str, Any],
) -> tuple[dict[int, int], dict[int, dict[str, Any]]]:
    block_start, _block_end = _span(block, len(source))
    marker_dot = block_start + 1
    body = _children(block)[0]
    spine_owner: dict[int, int] = {}
    receivers: dict[int, dict[str, Any]] = {}
    current = body
    while True:
        kind = current.get("kind")
        ref = current.get("ref")
        if type(ref) is not int:
            raise ShorthandProjectionError("shorthand receiver spine node has no candidate ref")
        if ref in spine_owner:
            raise ShorthandProjectionError("shorthand receiver spine contains a cycle or repeated node")
        spine_owner[ref] = block["ref"]
        start, _end = _span(current, len(source))
        if start != marker_dot:
            raise ShorthandProjectionError("shorthand receiver-spine nodes must preserve the authored dot start")
        if kind == "ImplicitBlockReceiver":
            _validate_implicit_receiver(current, source)
            receivers[ref] = current
            return spine_owner, receivers
        if kind == "Call":
            children = _children(current)
            form = current.get("call_form")
            name = current.get("name")
            name_span = current.get("name_span")
            if (
                not _exact_fields(current, _OWNER_CALL_FIELDS)
                or form not in {"Receiver", "ReceiverParenthesized"}
                or not children
                or (form == "Receiver" and len(children) != 1)
                or not isinstance(name, str)
                or not isinstance(name_span, list)
                or len(name_span) != 2
                or any(type(part) is not int for part in name_span)
                or not 0 <= name_span[0] < name_span[1] <= len(source)
                or source[name_span[0]:name_span[1]] != name.encode("utf-8")
            ):
                raise ShorthandProjectionError("shorthand body Call must be a source-owned receiver-form call")
            if name in _PIN_DEDICATED_SUFFIX_NAMES:
                raise ShorthandProjectionError(
                    "shorthand body suffix must preserve Crystal's dedicated node for this receiver spelling"
                )
            receiver_start, receiver_end = _span(children[0], len(source))
            call_end = _span(current, len(source))[1]
            name_start, name_end = name_span
            dot = _skip_horizontal(source, receiver_end, name_start)
            if (
                receiver_start != marker_dot
                or dot >= name_start
                or source[dot:dot + 1] != b"."
                or _skip_horizontal(source, dot + 1, name_start) != name_start
            ):
                raise ShorthandProjectionError("shorthand body Call receiver/name corridor must own one source dot")
            if form == "Receiver":
                if len(children) != 1 or call_end != name_end:
                    raise ShorthandProjectionError("shorthand Receiver Call must own exactly its receiver and method token")
            else:
                if call_end <= name_end or source[call_end - 1:call_end] != b")":
                    raise ShorthandProjectionError("shorthand parenthesized Call must own its closing delimiter")
                opener = _skip_horizontal(source, name_end, call_end - 1)
                if opener >= call_end - 1 or source[opener:opener + 1] != b"(":
                    raise ShorthandProjectionError("shorthand parenthesized Call must own its opening delimiter")
                argument_spans = [_span(child, len(source)) for child in children[1:]]
                if not argument_spans:
                    if _skip_horizontal(source, opener + 1, call_end - 1) != call_end - 1:
                        raise ShorthandProjectionError("empty shorthand call arguments contain unsupported syntax")
                else:
                    previous_end = opener + 1
                    for index, (argument_start, argument_end) in enumerate(argument_spans):
                        if not previous_end <= argument_start < argument_end <= call_end - 1:
                            raise ShorthandProjectionError("shorthand call arguments are outside their owned delimiters")
                        token = _skip_horizontal(source, previous_end, argument_start)
                        if index == 0:
                            if token != argument_start:
                                raise ShorthandProjectionError("first shorthand call argument has unsupported leading syntax")
                        elif token >= argument_start or source[token:token + 1] != b"," or _skip_horizontal(source, token + 1, argument_start) != argument_start:
                            raise ShorthandProjectionError("shorthand call arguments require source-owned comma separators")
                        previous_end = argument_end
                    tail = _skip_horizontal(source, previous_end, call_end - 1)
                    if tail != call_end - 1:
                        if source[tail:tail + 1] != b"," or _skip_horizontal(source, tail + 1, call_end - 1) != call_end - 1:
                            raise ShorthandProjectionError("shorthand call has unsupported syntax after its final argument")
            current = children[0]
            continue
        if kind in {"NilPredicate", "NilableCast"}:
            if not _exact_fields(current, _COMMON):
                raise ShorthandProjectionError(f"shorthand {kind} has unrelated metadata")
            _validate_special_suffix(source, current, marker_dot)
            current = _children(current)[0]
            continue
        raise ShorthandProjectionError(
            f"shorthand body receiver spine reached unsupported {kind}; only receiver calls and measured suffixes are admitted"
        )


def build_projection_plan(source: bytes, root: dict[str, Any]) -> ShorthandProjectionPlan:
    """Authenticate shorthand owner corridors, body spines, and allocation events.

    This is the isolated selector's proof boundary. General containment, exact
    node schemas outside this corridor, and dense refs are checked by the full
    SourceSpanProjector before an AST is returned.
    """
    if not isinstance(source, bytes) or not isinstance(root, dict):
        raise ShorthandProjectionError("shorthand projection requires source bytes and a candidate root")
    nodes, parents = _parent_index(root, len(source))
    blocks = {ref: raw for ref, raw in nodes.items() if raw.get("kind") == "ShorthandBlock"}
    owner_calls = {
        ref: raw for ref, raw in nodes.items()
        if raw.get("kind") == "Call" and raw.get("call_form") == "ReceiverParenthesizedShorthand"
    }
    if not blocks or not owner_calls or len(blocks) != len(owner_calls):
        raise ShorthandProjectionError("each receiver shorthand Call must own exactly one ShorthandBlock")

    owner_by_block: dict[int, dict[str, Any]] = {}
    blocks_by_ref: dict[int, dict[str, Any]] = {}
    owner_calls_by_ref: dict[int, dict[str, Any]] = {}
    floor_division_ancestor_refs: set[int] = set()
    transparent_method_body_group_refs: set[int] = set()
    for owner in owner_calls.values():
        children = _children(owner)
        if len(children) != 2 or children[1].get("kind") != "ShorthandBlock":
            raise ShorthandProjectionError("ReceiverParenthesizedShorthand must own exactly [receiver, ShorthandBlock]")
        block = children[1]
        _validate_owner_call(source, owner, block)
        floor_refs, transparent_group_refs = _validate_body_corridor(source, nodes, parents, owner)
        floor_division_ancestor_refs.update(floor_refs)
        transparent_method_body_group_refs.update(transparent_group_refs)
        block_ref = block["ref"]
        if block_ref in owner_by_block:
            raise ShorthandProjectionError("ShorthandBlock has more than one owning Call")
        owner_by_block[block_ref] = owner
        blocks_by_ref[block_ref] = block
        owner_calls_by_ref[owner["ref"]] = owner
    if set(owner_by_block) != set(blocks):
        raise ShorthandProjectionError("every ShorthandBlock must occupy one exact owner Call child slot")

    spine_owners: dict[int, int] = {}
    implicit_receivers: dict[int, dict[str, Any]] = {}
    block_bodies: dict[int, dict[str, Any]] = {}
    for block_ref, block in blocks_by_ref.items():
        block_bodies[block_ref] = _children(block)[0]
        spine, receivers = _validate_body_spine(source, block)
        if len(receivers) != 1:
            raise ShorthandProjectionError("each shorthand body spine must terminate at one implicit receiver")
        for ref, owner_ref in spine.items():
            if ref in spine_owners:
                raise ShorthandProjectionError("a receiver-spine node cannot be shared between shorthand owners")
            spine_owners[ref] = owner_ref
        implicit_receivers.update(receivers)
        descendants = set()
        pending = [block]
        while pending:
            node = pending.pop()
            if node.get("kind") == "ImplicitBlockReceiver":
                descendants.add(node["ref"])
            pending.extend(_children(node))
        if descendants != set(receivers):
            raise ShorthandProjectionError("all implicit receivers must belong to the authenticated body receiver spine")

    if {ref for ref, node in nodes.items() if node.get("kind") == "ImplicitBlockReceiver"} != set(implicit_receivers):
        raise ShorthandProjectionError("candidate tree contains an unowned ImplicitBlockReceiver")

    binding_module = _load_binding_plan_module()
    try:
        binding_plan = binding_module.build_binding_plan(source, root)
    except binding_module.BindingPlanError as error:
        raise ShorthandProjectionError(f"source-ordered binding plan rejected {error.code}: {error}") from error
    if set(binding_plan.shorthand_names_by_ref) != set(blocks_by_ref):
        raise ShorthandProjectionError("source-order allocator events do not cover each shorthand owner exactly once")
    if set(binding_plan.receiver_names_by_ref) != set(implicit_receivers):
        raise ShorthandProjectionError("source-order allocator events do not cover each implicit receiver exactly once")

    return ShorthandProjectionPlan(
        binding_plan=binding_plan,
        blocks_by_ref=blocks_by_ref,
        owner_calls_by_ref=owner_calls_by_ref,
        body_spine_owner_by_ref=spine_owners,
        implicit_receivers_by_ref=implicit_receivers,
        block_body_by_ref=block_bodies,
        owner_by_block_ref=owner_by_block,
        floor_division_ancestor_refs=frozenset(floor_division_ancestor_refs),
        transparent_method_body_group_refs=frozenset(transparent_method_body_group_refs),
        candidate_ref_ids=frozenset(nodes),
    )
