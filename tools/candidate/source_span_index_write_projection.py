"""Source-authenticated projection for the isolated indexed-write AST form."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any


class IndexWriteProjectionError(ValueError):
    """An indexed-write candidate lacks source or owner proof."""


INDEX_WRITE_SCHEMA = "index-write-v1"
_DEF_SCHEMA = "call-block-full-ast-v1"
_AST_SCHEMA = "generic-types-v2"
_BLOCK_SCHEMA = "call-block-params-v1"
_NODE_FIELDS = frozenset({
    "ref", "kind", "span", "path_is_absolute", "is_struct", "is_abstract", "children",
})
_CALL_FIELDS = _NODE_FIELDS | {"name", "call_form", "name_span"}
_METHOD_FIELDS = _NODE_FIELDS | {"name", "name_span", "end_span"}
_PARAMETER_BLOCK_FIELDS = _NODE_FIELDS | {
    "end_span", "block_parameters", "header_span",
}
_FALSE_FLAGS = ("path_is_absolute", "is_struct", "is_abstract")
_OTHER_OWNER_SELECTORS = (
    "case_schema", "case_control_schema", "property_schema",
    "nominal_constant_schema", "union_type_schema",
    "method_ivar_assignment_schema", "method_ivar_generic_parameter_schema",
    "index_read_schema", "visibility_receiver_method_schema",
    "visibility_receiver_class_variable_schema", "shorthand_block_schema",
)


def _fail(message: str) -> None:
    raise IndexWriteProjectionError(message)


def _kind(raw: Any) -> str | None:
    return raw.get("kind") if isinstance(raw, dict) else None


def _children(raw: dict[str, Any]) -> list[dict[str, Any]]:
    children = raw.get("children")
    if not isinstance(children, list) or any(not isinstance(child, dict) for child in children):
        _fail(f"{raw.get('kind')} children must be an ordered node list")
    return children


def _span(projector: Any, raw: dict[str, Any], field_name: str = "span") -> tuple[int, int]:
    return projector._span(raw, field_name)


def _false_flags(raw: dict[str, Any]) -> bool:
    return all(raw.get(flag) is False for flag in _FALSE_FLAGS)


def _isolated_selector_tuple(projector: Any) -> bool:
    return (
        getattr(projector, "index_write_schema", None) == INDEX_WRITE_SCHEMA
        and getattr(projector, "def_field_schema", None) == _DEF_SCHEMA
        and getattr(projector, "ast_field_schema", None) == _AST_SCHEMA
        and getattr(projector, "block_parameter_schema", None) == _BLOCK_SCHEMA
        and all(getattr(projector, selector, None) is None for selector in _OTHER_OWNER_SELECTORS)
    )


def _statement_nodes(projector: Any, body: dict[str, Any]) -> list[dict[str, Any]]:
    children = _children(body)
    if len(children) != 1:
        return []
    authored = children[0]
    if _kind(authored) == "Expressions":
        return _children(authored)
    return [authored]


@dataclass
class IndexWriteProjectionPlan:
    """Owner proofs derived from the complete raw candidate graph."""

    candidate_refs: frozenset[int]
    write_routes: dict[int, str]
    write_identities: dict[int, int]
    source: bytes
    bound_projector: Any
    _projected: set[int] = field(default_factory=set)

    def authenticates(self, projector: Any, raw: dict[str, Any], context: str) -> bool:
        ref = raw.get("ref")
        route = self.write_routes.get(ref) if type(ref) is int else None
        return (
            projector is self.bound_projector
            and projector.source == self.source
            and _isolated_selector_tuple(projector)
            and (context == "method-statement" if route == "method-body" else
                 context == "method-block-statement" if route == "call-block-body" else False)
            and self.write_identities.get(ref) == id(raw)
        )

    def mark_projected(self, raw: dict[str, Any]) -> None:
        ref = raw.get("ref")
        if type(ref) is not int or ref not in self.write_routes:
            _fail("IndexWrite projection does not match a complete-tree owner proof")
        if ref in self._projected:
            _fail("IndexWrite owner proof was consumed more than once")
        self._projected.add(ref)

    def validate_complete(self, seen_refs: set[int] | frozenset[int]) -> None:
        expected = set(self.write_routes)
        if self._projected != expected:
            missing = sorted(expected - self._projected)
            extra = sorted(self._projected - expected)
            _fail(f"IndexWrite projection did not consume every owner proof: missing={missing} extra={extra}")
        if frozenset(seen_refs) != self.candidate_refs:
            missing = sorted(self.candidate_refs - frozenset(seen_refs))
            extra = sorted(frozenset(seen_refs) - self.candidate_refs)
            _fail(f"candidate ref accounting mismatch: missing={missing} extra={extra}")
        if self.candidate_refs != frozenset(range(len(self.candidate_refs))):
            _fail("candidate refs must be dense from zero for a complete IndexWrite projection")


def _validate_block_parameter(projector: Any, block: dict[str, Any]) -> None:
    if set(block) != _PARAMETER_BLOCK_FIELDS or not _false_flags(block):
        _fail("call-block index-write owner requires exact authored Block metadata")
    parameters = block.get("block_parameters")
    if not isinstance(parameters, list):
        _fail("call-block index-write owner requires an ordered authored Block parameter list")
    block_start, block_end = _span(projector, block)
    end_start, end_end = _span(projector, block, "end_span")
    source = projector.source
    if (block_end - block_start < 5 or source[block_start:block_start + 2] != b"do" or
            not _keyword_boundary(source, block_start + 2) or
            source[end_start:end_end] != b"end" or not _keyword_boundary(source, end_end)):
        _fail("authored Block must own its exact do and end source layout")
    block_children = _children(block)
    if not block_children:
        _fail("indexed-write CallWithBlock requires a nonempty complete Block body")
    if any(_kind(statement) == "Expressions" for statement in block_children):
        _fail("raw Block.children are direct statements and cannot wrap them in Expressions")
    body_spans = [_span(projector, statement) for statement in block_children]
    body_start = body_spans[0][0]
    parameter_helper = _load_block_parameter_helper()
    try:
        parameter_helper._validate_parameter_header(projector, block, body_start)
    except parameter_helper.BlockParameterProjectionError as error:
        _fail(f"authored Block parameter metadata is not source-authentic: {error}")
    previous_end = body_spans[0][0]
    for body_start, body_end in body_spans:
        if (body_start < previous_end or body_end <= body_start or
                projector._skip_syntax_trivia(previous_end, body_start) != body_start):
            _fail("CallWithBlock body statements must be nonempty, ordered, and source-separated")
        previous_end = body_end
    header_value = block.get("header_span")
    header_end = header_value[1] if isinstance(header_value, list) and len(header_value) == 2 else block_start + 2
    if (body_spans[0][0] < header_end or body_spans[-1][1] > end_start or
            projector._skip_syntax_trivia(header_end, body_spans[0][0]) != body_spans[0][0] or
            projector._skip_syntax_trivia(body_spans[-1][1], end_start) != end_start):
        _fail("CallWithBlock body must lie between the authored parameter header and closing end")


def _valid_call_block_owner(projector: Any, raw: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    if _kind(raw) != "CallWithBlock" or set(raw) != _NODE_FIELDS or not _false_flags(raw):
        _fail("indexed-write block owner must be an exact receiver-form CallWithBlock")
    children = _children(raw)
    if len(children) != 2 or [_kind(child) for child in children] != ["Call", "Block"]:
        _fail("indexed-write CallWithBlock requires ordered Call and Block children")
    call, block = children
    if (set(call) != _CALL_FIELDS or not _false_flags(call) or
            call.get("call_form") != "Receiver" or not isinstance(call.get("name"), str) or
            not call.get("name") or len(_children(call)) != 1):
        _fail("indexed-write owner requires one ordinary receiver-form method Call")
    try:
        _load_legacy_block_helper()._validate_call(projector, call)
    except ValueError as error:
        _fail(f"indexed-write owner Call lacks source-authentic receiver geometry: {error}")
    _validate_block_parameter(projector, block)
    call_span = _span(projector, call)
    block_span = _span(projector, block)
    receiver_span = _span(projector, _children(call)[0])
    wrapper_span = _span(projector, raw)
    if (wrapper_span != (receiver_span[0], block_span[1]) or
            call_span[1] >= block_span[0] or
            projector._skip_syntax_trivia(call_span[1], block_span[0]) != block_span[0]):
        _fail("CallWithBlock must own its exact receiver Call, intervening trivia, and Block")
    return call, block


def _keyword_boundary(source: bytes, end: int) -> bool:
    if end >= len(source):
        return True
    byte = source[end]
    return not (
        byte == 0x5F or 0x30 <= byte <= 0x39 or 0x41 <= byte <= 0x5A or
        0x61 <= byte <= 0x7A or byte >= 0x80 or byte in (0x21, 0x3F)
    )


def _valid_receiver_free_method(projector: Any, method: dict[str, Any]) -> bool:
    if set(method) != _METHOD_FIELDS or not _false_flags(method):
        return False
    children = _children(method)
    if len(children) != 2 or [_kind(child) for child in children] != ["MethodSignature", "MethodBody"]:
        return False
    name = method.get("name")
    if not isinstance(name, str) or not name:
        return False
    try:
        method_start, method_end = _span(projector, method)
        name_start, name_end = _span(projector, method, "name_span")
        end_start, end_end = _span(projector, method, "end_span")
        signature_start, signature_end = _span(projector, children[0])
        body_start, body_end = _span(projector, children[1])
    except ValueError:
        return False
    source = projector.source
    return (
        method_start + 3 <= name_start < name_end <= signature_start <= signature_end <= body_start <= body_end
        and end_start <= method_end == end_end
        and source[method_start:method_start + 3] == b"def"
        and projector._skip_syntax_trivia(method_start + 3, name_start) == name_start
        and source[name_start:name_end] == name.encode("utf-8")
        and source[end_start:end_end] == b"end"
        and source[method_end - 3:method_end] == b"end"
        and projector._skip_syntax_trivia(signature_end, body_start) == body_start
        and projector._skip_syntax_trivia(body_end, end_start) == end_start
    )


def _load_legacy_block_helper() -> Any:
    import importlib.util
    import sys
    from pathlib import Path

    module_name = "_adamas_source_span_block_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_block_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            _fail("cannot load the measured CallWithBlock source validator")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    return module


def _load_block_parameter_helper() -> Any:
    import importlib.util
    import sys
    from pathlib import Path

    module_name = "_adamas_source_span_block_parameter_projection"
    module = sys.modules.get(module_name)
    if module is None:
        helper_path = Path(__file__).with_name("source_span_block_parameter_projection.py")
        spec = importlib.util.spec_from_file_location(module_name, helper_path)
        if spec is None or spec.loader is None:
            _fail("cannot load the authored Block parameter validator")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception:
            sys.modules.pop(module_name, None)
            raise
    return module


def _block_statements(block: dict[str, Any]) -> list[dict[str, Any]]:
    # The raw parser emits Block.children as the direct ordered statement refs.
    return _children(block)


def build_projection_plan(source: bytes, root: dict[str, Any], projector: Any) -> IndexWriteProjectionPlan:
    """Authenticate every indexed-write candidate against its whole tree and owner chain."""
    if not _isolated_selector_tuple(projector):
        _fail("index-write-v1 requires its isolated full-AST and authored-block selector tuple")
    if not isinstance(source, bytes) or source != projector.source or not isinstance(root, dict):
        _fail("IndexWrite owner proof requires source bytes and one complete candidate root")
    if _kind(root) not in {"ClassDef", "ModuleDef"}:
        _fail("IndexWrite projection requires a complete ClassDef or ModuleDef root")

    refs: set[int] = set()
    by_identity: dict[int, dict[str, Any]] = {}
    write_nodes: list[dict[str, Any]] = []
    pending = [root]
    while pending:
        raw = pending.pop()
        if not isinstance(raw, dict):
            _fail("candidate tree contains a non-object node")
        ref = raw.get("ref")
        if type(ref) is not int or ref < 0 or ref in refs:
            _fail("complete candidate topology requires unique non-negative node refs")
        refs.add(ref)
        by_identity[id(raw)] = raw
        start, end = _span(projector, raw)
        if not 0 <= start <= end <= len(source):
            _fail("candidate topology contains a source span outside its bound source")
        projector.positions.at(start)
        if start < end:
            projector.positions.end_at(start, end)
        children = _children(raw)
        if _kind(raw) == "Call" and (
            raw.get("call_form") == "IndexWrite" or raw.get("name") == "[]="
        ):
            write_nodes.append(raw)
        pending.extend(reversed(children))

    root_children = _children(root)
    if (len(root_children) != 2 or _kind(root_children[0]) != "Path" or
            _kind(root_children[1]) != "NominalBody"):
        _fail("indexed-write root requires a direct ClassDef/ModuleDef NominalBody")
    methods: list[dict[str, Any]] = []
    # RawByteRange is nested inside the module's direct nominal body. Discover
    # owners at every source-authentic nominal endpoint, while still rejecting
    # visibility wrappers and receiver-form MethodDefs at the final member edge.
    for nominal in by_identity.values():
        if _kind(nominal) not in {"ClassDef", "ModuleDef"}:
            continue
        type_children = _children(nominal)
        if (len(type_children) != 2 or _kind(type_children[0]) != "Path" or
                _kind(type_children[1]) != "NominalBody"):
            continue
        for member in _children(type_children[1]):
            if _kind(member) != "MethodDef" or not _valid_receiver_free_method(projector, member):
                continue
            methods.append(member)

    routes: dict[int, str] = {}
    identities: dict[int, int] = {}
    for method in methods:
        body = _children(method)[1]
        if not _false_flags(method) or len(_children(method)) != 2:
            continue
        method_statements = _statement_nodes(projector, body)
        for statement in method_statements:
            if _kind(statement) == "Call" and (
                statement.get("call_form") == "IndexWrite" or statement.get("name") == "[]="
            ):
                ref = statement.get("ref")
                if type(ref) is not int or ref in routes:
                    _fail("a complete indexed-write node has multiple method-body owners")
                routes[ref] = "method-body"
                identities[ref] = id(statement)
            if _kind(statement) != "CallWithBlock":
                continue
            _call, block = _valid_call_block_owner(projector, statement)
            for block_statement in _block_statements(block):
                if _kind(block_statement) != "Call" or not (
                    block_statement.get("call_form") == "IndexWrite" or
                    block_statement.get("name") == "[]="
                ):
                    continue
                ref = block_statement.get("ref")
                if type(ref) is not int or ref in routes:
                    _fail("a complete indexed-write node has multiple call-block owners")
                routes[ref] = "call-block-body"
                identities[ref] = id(block_statement)

    if len(routes) != len(write_nodes):
        orphaned = sorted(
            raw.get("ref") for raw in write_nodes
            if type(raw.get("ref")) is int and raw.get("ref") not in routes
        )
        _fail(f"IndexWrite Call lacks an admitted complete-statement owner: refs={orphaned}")
    for raw in write_nodes:
        ref = raw.get("ref")
        if (type(ref) is not int or by_identity.get(id(raw)) is not raw or
                set(raw) != _CALL_FIELDS or not _false_flags(raw) or
                raw.get("call_form") != "IndexWrite" or raw.get("name") != "[]="):
            _fail("indexed-write Call requires the exact name[]= and IndexWrite candidate form")
        children = _children(raw)
        if len(children) != 3:
            _fail("IndexWrite requires ordered receiver, index, and RHS children")
        receiver, index, rhs = children
        for child in children:
            start, end = _span(projector, child)
            if start >= end:
                _fail("IndexWrite receiver, index, and RHS must all have nonempty source spans")
        receiver_start, receiver_end = _span(projector, receiver)
        index_start, index_end = _span(projector, index)
        rhs_start, rhs_end = _span(projector, rhs)
        call_start, call_end = _span(projector, raw)
        name_start, name_end = _span(projector, raw, "name_span")
        source = projector.source
        opening = receiver_end
        if (call_start != receiver_start or call_end != rhs_end or
                name_start != opening or name_end != opening or
                opening >= len(source) or source[opening:opening + 1] != b"["):
            _fail("IndexWrite must own its exact receiver-to-RHS span and zero-width bracket name point")
        if projector._skip_syntax_trivia(opening + 1, index_start) != index_start:
            _fail("IndexWrite bracket content must own one complete index expression")
        closing = projector._skip_syntax_trivia(index_end, rhs_start)
        if closing is None or closing >= rhs_start or source[closing:closing + 1] != b"]":
            _fail("IndexWrite index must be followed by its source-owned closing bracket")
        equals = _skip_horizontal_trivia(source, closing + 1, rhs_start)
        if (equals is None or equals >= rhs_start or source[equals:equals + 1] != b"=" or
                _skip_horizontal_trivia(source, equals + 1, rhs_start) != rhs_start or
                source[equals + 1:equals + 2] in {b"=", b">", b"~"}):
            _fail("IndexWrite requires horizontal-only gaps around one plain source-owned equals")
        if len(source) < index_end or index_start >= index_end:
            _fail("IndexWrite index span is empty or outside its source revision")

        # An admitted write cannot hide another write under its receiver, index,
        # or value. Each candidate write must itself be the complete statement.
        descendants = list(children)
        while descendants:
            descendant = descendants.pop()
            if descendant.get("call_form") == "IndexWrite" or descendant.get("name") == "[]=":
                _fail("recursive IndexWrite expressions are outside the admitted RHS/operand grammar")
            descendants.extend(_children(descendant))

    return IndexWriteProjectionPlan(
        frozenset(refs), routes, identities, source, projector,
    )


def _skip_horizontal_trivia(source: bytes, start: int, end: int) -> int | None:
    if not 0 <= start <= end <= len(source):
        return None
    cursor = start
    while cursor < end and source[cursor] in (0x20, 0x09):
        cursor += 1
    return cursor


def project_index_write(projector: Any, raw: dict[str, Any], context: str) -> Any:
    """Emit the Crystal::Call fields for an owner-authenticated indexed write."""
    plan = projector._index_write_projection_plan
    if plan is None or not plan.authenticates(projector, raw, context):
        _fail("IndexWrite Call is not the complete expression of an admitted method statement")
    plan.mark_projected(raw)
    children = _children(raw)
    call_span = _span(projector, raw)
    name_span = _span(projector, raw, "name_span")
    fields = {
        "name": "[]=",
        "name_size": 0,
        "has_obj": True,
        "visibility": "Public",
        "global": False,
        "expansion": False,
        "args_in_brackets": True,
        "has_parentheses": False,
        "has_named_args": False,
        "has_block": False,
        "has_block_arg": False,
        "has_doc": False,
    }
    return projector._make(
        "Crystal::Call", call_span, fields, name_span=name_span,
        children=[
            ("obj", lambda: projector.emit(children[0], context="expression")),
            ("args[0]", lambda: projector.emit(children[1], context="expression")),
            ("args[1]", lambda: projector.emit(children[2], context="expression")),
        ],
    )
