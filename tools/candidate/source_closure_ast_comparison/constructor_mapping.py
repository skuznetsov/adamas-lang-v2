"""Constructor-owned mappings for a narrow authenticated candidate AST slice.

The mapper is intentionally pure: it accepts the already authenticated wire
document, its validated graph, source bytes, and versioned schemas. It never
opens Pin artifacts or derives values from paired expected output.
"""

from __future__ import annotations

from dataclasses import dataclass
import importlib.util
from pathlib import Path
import re
import sys
from typing import Any


@dataclass(frozen=True)
class MappingUnsupported(Exception):
    code: str
    path: str
    reason: str
    consumed_source_roles: tuple[Any, ...] = ()
    generated_constructor_nodes: tuple[Any, ...] = ()


@dataclass(frozen=True)
class GeneratedConstructorNode:
    pin_kind: str
    role: str
    source_refs: tuple[Any, ...]


@dataclass(frozen=True)
class MappingResult:
    tree: dict[str, Any]
    consumed_source_roles: tuple[Any, ...]
    generated_constructor_nodes: tuple[GeneratedConstructorNode, ...]


@dataclass(eq=False)
class _PinObject:
    type_name: str
    values: dict[str, Any]


class _Context:
    def __init__(
        self,
        graph: Any,
        source_bytes: bytes,
        pin_schema: dict[str, Any],
        member_path: str,
        source_index: Any,
        named_call_plan: Any | None = None,
    ):
        self.graph = graph
        self.source = source_bytes
        self.schema = pin_schema
        self.member_path = member_path
        self.source_index = source_index
        self.named_call_plan = named_call_plan
        self.generated: list[GeneratedConstructorNode] = []
        self.cache: dict[Any, _PinObject] = {}
        self.consumed_roles: set[Any] = set()


class _MappingAPI:
    """Small constructor-mapping surface shared by the family modules."""

    def __init__(self, ctx: _Context) -> None:
        self.ctx = ctx
        self.source = ctx.source
        self.schema = ctx.schema
        self.member_path = ctx.member_path

    def node(self, ref: Any) -> dict[str, Any]:
        return self.ctx.graph.nodes[ref]

    def named_call(self, ref: Any) -> Any | None:
        plan = self.ctx.named_call_plan
        return None if plan is None else plan.call_for(ref)

    def named_argument(self, ref: Any) -> Any | None:
        plan = self.ctx.named_call_plan
        return None if plan is None else plan.named_for(ref)

    def children(self, ref: Any) -> list[Any]:
        return _children(self.ctx, ref)

    def parent(self, ref: Any) -> Any | None:
        """Return the already-validated direct parent reference in O(1)."""
        return self.ctx.graph.parent_of[ref]

    def last_child(self, ref: Any) -> Any | None:
        """Return the final ordered child reference without materializing siblings."""
        children = self.node(ref)["children"]
        if not children:
            return None
        raw_ref = children[-1]
        return type(ref)(raw_ref["arena_ref"], raw_ref["slot"])

    def map_node(self, ref: Any) -> _PinObject:
        return _map_node(self.ctx, ref)

    def span(self, ref: Any) -> tuple[int, int]:
        return _span(self.ctx, ref)

    def span_end(self, ref: Any) -> int:
        return _span_end(self.ctx, ref)

    def ordered_slot_span(
        self,
        refs: list[Any],
        anchor_ref: Any,
        *,
        require_anchor_span: bool = True,
    ) -> tuple[int, int]:
        return _ordered_slot_span(
            self.ctx, refs, anchor_ref, require_anchor_span=require_anchor_span
        )

    def location(self, offset: int) -> dict[str, Any]:
        return _location(self.ctx, offset)

    def neutral(self, ref: Any, *, except_fields: tuple[str, ...] = (), allow_block_parameters: bool = False) -> None:
        _neutral(self.node(ref), ref, except_fields=except_fields, allow_block_parameters=allow_block_parameters)

    def base_values(self, ref: Any, **kwargs: Any) -> dict[str, Any]:
        return _base_values(self.ctx, ref, **kwargs)

    def object(self, ref: Any, short_type: str, values: dict[str, Any]) -> _PinObject:
        return _object(self.ctx, ref, short_type, values)

    def sequence(self, type_name: str, values: list[Any]) -> dict[str, Any]:
        return _sequence(type_name, values)

    def enum(self, ref: Any, type_name: str, declared_type: str, name: str) -> dict[str, Any]:
        return _enum_value(self.ctx, ref, type_name, declared_type, name)

    def consume(self, ref: Any) -> None:
        _consume_candidate_node(self.ctx, ref)

    def unsupported(self, ref: Any, code: str, field: str, reason: str) -> None:
        raise MappingUnsupported(code, _node_path(ref, field), reason)

    def from_slots(
        self,
        refs: list[Any],
        anchor_ref: Any,
        *,
        role: str,
        reanchor_to_slot: bool = False,
        require_anchor_span: bool = True,
    ) -> _PinObject:
        return _from_slots(
            self.ctx,
            refs,
            anchor_ref,
            role=role,
            reanchor_to_slot=reanchor_to_slot,
            require_anchor_span=require_anchor_span,
        )

    def record_generated(self, pin_kind: str, role: str, source_refs: tuple[Any, ...]) -> None:
        self.ctx.generated.append(GeneratedConstructorNode(pin_kind, role, source_refs))

    def ascii_bytes(self, value: str, ref: Any, field: str) -> bytes:
        return _ascii_bytes(value, ref, field)


_FAMILY_DIR = Path(__file__).resolve().parent
_FAMILY_MODULES: dict[str, Any] = {}
_FAMILY_ROSTER = frozenset({
    "call_mapping",
    "control_mapping",
    "definition_mapping",
    "expression_mapping",
    "leaf_mapping",
    "type_mapping",
})
_CONSTANT_SEGMENT = re.compile(r"[A-Z][A-Za-z0-9_]*\Z")


def _family(name: str) -> Any:
    if name not in _FAMILY_ROSTER:
        raise RuntimeError(f"constructor family {name!r} is outside the fixed module roster")
    if name in _FAMILY_MODULES:
        return _FAMILY_MODULES[name]
    module_name = f"_adamas_source_closure_{name}"
    path = _FAMILY_DIR / f"{name}.py"
    existing = sys.modules.get(module_name)
    if existing is not None:
        if Path(existing.__file__).resolve() != path.resolve():
            raise RuntimeError(f"family module name {module_name!r} is bound to another file")
        module = existing
    else:
        spec = importlib.util.spec_from_file_location(module_name, path)
        if spec is None or spec.loader is None:
            raise RuntimeError(f"could not load fixed constructor family {path}")
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        try:
            spec.loader.exec_module(module)
        except BaseException:
            sys.modules.pop(module_name, None)
            raise
    _FAMILY_MODULES[name] = module
    return module


def _location(ctx: _Context, offset: int) -> dict[str, Any]:
    location = ctx.source_index.at_boundary(offset)
    return {
        "$record": "Crystal::Location",
        "fields": [
            {"name": "filename", "value": ctx.member_path},
            {"name": "line_number", "value": location.line},
            {"name": "column_number", "value": location.column},
        ],
    }


def _span(ctx: _Context, ref: Any) -> tuple[int, int]:
    raw = ctx.graph.nodes[ref]["span"]
    start, end = raw["start_byte"], raw["end_byte"]
    if type(start) is not int or type(end) is not int or not 0 <= start <= end <= len(ctx.source):
        raise MappingUnsupported("UnknownCandidateSpan", f"tree.nodes[a0:{ref.slot}].span", "span is not a source-bound byte range")
    return start, end


def _span_end(ctx: _Context, ref: Any) -> int:
    start, end = _span(ctx, ref)
    return end - 1 if end > start else start


def _node_path(ref: Any, field: str | None = None) -> str:
    base = f"tree.nodes[a0:{ref.slot}]"
    return base if field is None else f"{base}.{field}"


def _neutral(
    node: dict[str, Any],
    ref: Any,
    *,
    except_fields: tuple[str, ...] = (),
    allow_block_parameters: bool = False,
) -> None:
    allowed = set(except_fields) | {"kind", "span", "children", "block_parameters"}
    if node["block_parameters"] and not allow_block_parameters:
        raise MappingUnsupported(
            "ConstructorMappingNotImplemented",
            _node_path(ref, "block_parameters"),
            f"block parameters on {node['kind']} are not admitted by this constructor mapping",
        )
    for field in (
        "name", "value", "call_form", "name_span", "path_is_absolute",
        "is_struct", "is_abstract", "visibility", "end_span",
        "integer_literal", "header_span",
    ):
        if field in allowed:
            continue
        neutral: Any = False if field in {"path_is_absolute", "is_struct", "is_abstract"} else None
        if node[field] != neutral:
            raise MappingUnsupported(
                "NonNeutralCandidateFact",
                _node_path(ref, field),
                f"field is inapplicable to {node['kind']} and must retain its explicit neutral value {neutral!r}",
            )


def _children(ctx: _Context, ref: Any) -> list[Any]:
    node_type = type(ref)
    return [node_type(item["arena_ref"], item["slot"]) for item in ctx.graph.nodes[ref]["children"]]


def _consume_candidate_node(ctx: _Context, ref: Any) -> None:
    """Account the node record and its ordered child/block-parameter roles.

    Call only after the constructor-specific rule has checked the node's
    applicable fields, validated the neutral fields, and recursively mapped
    each child (or rejected nonempty child/parameter structures).
    """
    prefix = f"tree.nodes[a0:{ref.slot}]"
    ctx.consumed_roles.update(
        role for role in ctx.graph.source_roles if role.role.startswith(prefix)
    )


def _mapping_failure_with_accounting(ctx: _Context, exc: MappingUnsupported) -> MappingUnsupported:
    ordered_consumed = tuple(
        role for role in ctx.graph.source_roles if role in ctx.consumed_roles
    )
    return MappingUnsupported(
        exc.code,
        exc.path,
        exc.reason,
        ordered_consumed,
        tuple(ctx.generated),
    )


def _ascii_bytes(value: str, ref: Any, field: str) -> bytes:
    try:
        return value.encode("ascii")
    except UnicodeEncodeError as exc:
        raise MappingUnsupported(
            "UnknownSourceGeometry",
            _node_path(ref, field),
            "non-ASCII source-token mapping is not admitted",
        ) from exc


def _ordered_slot_span(
    ctx: _Context,
    refs: list[Any],
    anchor_ref: Any,
    *,
    require_anchor_span: bool = True,
) -> tuple[int, int]:
    anchor_start, anchor_end = _span(ctx, anchor_ref)
    if not refs:
        if require_anchor_span and anchor_start != anchor_end:
            raise MappingUnsupported(
                "NonEmptyConstructorSlot",
                _node_path(anchor_ref, "span"),
                "an empty constructor-owned expression slot must have a zero-width source anchor",
            )
        return anchor_start, anchor_end
    child_spans = [_span(ctx, child_ref) for child_ref in refs]
    if any(start >= end for start, end in child_spans):
        raise MappingUnsupported(
            "EmptyExpressionSpan",
            _node_path(anchor_ref, "children"),
            "constructor-owned expression children must have nonempty source spans",
        )
    if any(left[1] > right[0] for left, right in zip(child_spans, child_spans[1:])):
        raise MappingUnsupported(
            "OverlappingExpressionSpans",
            _node_path(anchor_ref, "children"),
            "ordered constructor-owned expressions have overlapping or reversed source spans",
        )
    if require_anchor_span and (anchor_start != child_spans[0][0] or anchor_end != child_spans[-1][1]):
        raise MappingUnsupported(
            "ConstructorSlotSpanMismatch",
            _node_path(anchor_ref, "span"),
            "constructor-owned expression slot must span exactly its first through last child",
        )
    return anchor_start, anchor_end


def _apply_slot_anchor(ctx: _Context, result: _PinObject, start: int, end: int) -> _PinObject:
    """Apply Crystal's mutating ``.at(original_node)`` behavior in place.

    In-place mutation is important for constructor-created reciprocal AST
    identity such as ``Call.block`` and ``Block.call``.
    """
    result.values["location"] = _location(ctx, start)
    result.values["end_location"] = _location(ctx, end - 1) if end > start else None
    return result


def _base_values(ctx: _Context, ref: Any, *, name_size: int = 0, name_location: Any = None,
                 location_start: int | None = None, location_end: int | None = None,
                 end_location: Any = ... , visibility: str = "Public") -> dict[str, Any]:
    start, end = _span(ctx, ref)
    if location_start is None:
        location_start = start
    if location_end is None:
        location_end = _span_end(ctx, ref)
    if end_location is ...:
        end_location = _location(ctx, location_end) if end > start else None
    return {
        "location": _location(ctx, location_start),
        "end_location": end_location,
        "doc": None,
        "name_location": name_location,
        "name_size": name_size,
        "visibility": _enum_value(ctx, ref, "Crystal::Visibility", "Visibility", visibility),
    }


def _object(ctx: _Context, ref: Any, short_type: str, values: dict[str, Any]) -> _PinObject:
    type_name = "Crystal::" + short_type
    fields_by_name = {field["name"]: field for field in ctx.schema["classes"] if field["name"] == short_type}
    if not fields_by_name:
        raise MappingUnsupported("PinSchemaTypeMissing", _node_path(ref, "kind"), f"Pin schema has no class {type_name}")
    return _PinObject(type_name, values)


def _sequence(type_name: str, values: list[Any]) -> dict[str, Any]:
    return {"$sequence": type_name, "items": values}


def _enum_value(ctx: _Context, ref: Any, type_name: str, declared_type: str, name: str) -> dict[str, Any]:
    matches = [row for row in ctx.schema.get("enum_domains", []) if row.get("name") == type_name]
    if len(matches) != 1:
        raise MappingUnsupported(
            "PinEnumSchemaAmbiguous",
            _node_path(ref, "kind"),
            f"Pin schema does not uniquely define enum domain {type_name}",
        )
    variants = [row for row in matches[0].get("variants", []) if row.get("name") == name]
    if len(variants) != 1 or type(variants[0].get("value")) is not int:
        raise MappingUnsupported(
            "PinEnumMemberMissing",
            _node_path(ref, "kind"),
            f"Pin schema does not uniquely define enum member {type_name}::{name}",
        )
    return {"$enum": type_name, "declared_type": declared_type, "name": name, "value": variants[0]["value"]}


def _map_leaf(ctx: _Context, ref: Any) -> _PinObject:
    node = ctx.graph.nodes[ref]
    kind = node["kind"]
    start, end = _span(ctx, ref)
    if kind == "Nop":
        _neutral(node, ref)
        if node["children"]:
            raise MappingUnsupported("MalformedNopChildren", _node_path(ref, "children"), "Nop cannot own syntax children")
        if start != end:
            raise MappingUnsupported("MalformedNopSpan", _node_path(ref, "span"), "Nop must have a zero-width source anchor")
        return _object(ctx, ref, "Nop", {
            **_base_values(ctx, ref, end_location=None),
            "location": None,
        })
    raise MappingUnsupported(
        "ConstructorMappingNotImplemented",
        _node_path(ref, "kind"),
        f"no constructor-owned Pin mapping is admitted yet for candidate kind {kind!r}",
    )


def _map_path(ctx: _Context, ref: Any) -> _PinObject:
    node = ctx.graph.nodes[ref]
    _neutral(node, ref, except_fields=("path_is_absolute",))
    children = _children(ctx, ref)
    if not children:
        raise MappingUnsupported("EmptyPath", _node_path(ref, "children"), "Path requires at least one PathSegment")
    names: list[str] = []
    segment_refs: list[Any] = []
    prior_end: int | None = None
    for child_ref in children:
        child = ctx.graph.nodes[child_ref]
        if child["kind"] != "PathSegment":
            raise MappingUnsupported("MalformedPathSegment", _node_path(child_ref, "kind"), "Path children must be PathSegment nodes")
        _neutral(child, child_ref, except_fields=("name",))
        if child["children"]:
            raise MappingUnsupported("MalformedPathSegment", _node_path(child_ref, "children"), "PathSegment cannot own children")
        name = child["name"]
        if type(name) is not str or not _CONSTANT_SEGMENT.fullmatch(name):
            raise MappingUnsupported("MalformedPathSegment", _node_path(child_ref, "name"), "path component must be a simple ASCII constant identifier")
        seg_start, seg_end = _span(ctx, child_ref)
        if ctx.source[seg_start:seg_end] != _ascii_bytes(name, child_ref, "name"):
            raise MappingUnsupported("PathSourceMismatch", _node_path(child_ref, "name"), "path component differs from its source token")
        if prior_end is not None and ctx.source[prior_end:seg_start] != b"::":
            raise MappingUnsupported("PathSeparatorMismatch", _node_path(ref, "children"), "path components are not separated by source `::`")
        prior_end = seg_end
        names.append(name)
        segment_refs.append(child_ref)
    global_path = node["path_is_absolute"]
    if type(global_path) is not bool:
        raise MappingUnsupported("MalformedCandidateFlag", _node_path(ref, "path_is_absolute"), "path_is_absolute must be boolean")
    start, end = _span(ctx, ref)
    prefix = b"::" if global_path else b""
    rendered = prefix + b"::".join(_ascii_bytes(name, ref, "children") for name in names)
    if ctx.source[start:end] != rendered:
        raise MappingUnsupported("PathSourceMismatch", _node_path(ref, "span"), "path range is not the candidate's ordered qualified name")
    name_size = sum(len(name) for name in names) + (len(names) + (0 if global_path else -1)) * 2
    result = _object(ctx, ref, "Path", {
        **_base_values(ctx, ref, name_size=name_size),
        "names": _sequence("Array(String)", names),
        "global": global_path,
    })
    for child_ref in segment_refs:
        _consume_candidate_node(ctx, child_ref)
    return result


def _from_slots(
    ctx: _Context,
    refs: list[Any],
    anchor_ref: Any,
    *,
    role: str,
    reanchor_to_slot: bool = False,
    require_anchor_span: bool = True,
) -> _PinObject:
    start, end = _ordered_slot_span(ctx, refs, anchor_ref, require_anchor_span=require_anchor_span)
    if not refs:
        if role.startswith("MethodBody."):
            raise MappingUnsupported(
                "EmptyMethodBodyNotAdmitted",
                _node_path(anchor_ref, "children"),
                "empty method bodies require the parser's distinct body-absent branch",
            )
        # Expressions.from(empty) constructs a default Nop with nil locations.
        result = _object(ctx, anchor_ref, "Nop", {
            **_base_values(ctx, anchor_ref, end_location=None),
            "location": None,
        })
        ctx.generated.append(GeneratedConstructorNode("Crystal::Nop", role, (anchor_ref,)))
        return result

    mapped = [_map_node(ctx, item) for item in refs]
    if len(mapped) == 1:
        result = mapped[0]
    else:
        result = _object(ctx, anchor_ref, "Expressions", {
            **_base_values(ctx, anchor_ref, end_location=None),
            "expressions": _sequence("Array(ASTNode)", mapped),
            "keyword": _enum_value(ctx, anchor_ref, "Crystal::Expressions::Keyword", "Keyword", "None"),
        })
        ctx.generated.append(GeneratedConstructorNode("Crystal::Expressions", role, (anchor_ref,)))

        # Expressions.from leaves stored coordinates nil; getters use the
        # first child's start and last child's end.
        result.values["location"] = mapped[0].values.get("location")
        result.values["end_location"] = mapped[-1].values.get("end_location")

    if reanchor_to_slot:
        # Def's body-present parser branch applies .at(original_body), which
        # mutates the singleton or wrapper with the body's coordinates.
        result = _apply_slot_anchor(ctx, result, start, end)
    return result


def _map_node(ctx: _Context, ref: Any) -> _PinObject:
    if ref in ctx.cache:
        return ctx.cache[ref]
    node = ctx.graph.nodes[ref]
    kind = node["kind"]
    if kind == "Path":
        result = _map_path(ctx, ref)
    elif kind == "Nop":
        result = _map_leaf(ctx, ref)
    elif kind == "Expressions":
        _neutral(node, ref)
        child_refs = _children(ctx, ref)
        if not child_refs:
            raise MappingUnsupported(
                "ExplicitEmptyExpressionsNotAdmitted",
                _node_path(ref, "children"),
                "empty Expressions is admitted only through a constructor-owned Expressions.from slot",
            )
        _ordered_slot_span(ctx, child_refs, ref)
        children = [_map_node(ctx, child) for child in child_refs]
        result = _object(ctx, ref, "Expressions", {
            **_base_values(ctx, ref, end_location=None),
            "expressions": _sequence("Array(ASTNode)", children),
            "keyword": _enum_value(ctx, ref, "Crystal::Expressions::Keyword", "Keyword", "None"),
        })
        result.values["location"] = children[0].values.get("location")
        result.values["end_location"] = children[-1].values.get("end_location")
    elif kind in {"NominalBody", "MethodBody"}:
        _neutral(node, ref)
        children = _children(ctx, ref)
        result = _from_slots(
            ctx,
            children,
            ref,
            role=f"{kind}.Expressions.from[a0:{ref.slot}]",
            reanchor_to_slot=(kind == "MethodBody"),
        )
    elif kind in {"ClassDef", "ModuleDef", "EnumDef", "EnumMember", "MethodDef", "MethodSelfReceiver", "MethodParameter", "InstanceVariableParameter", "VisibilityModifier"}:
        result = _family("definition_mapping").map_node(ctx, ref, _MappingAPI(ctx))
    elif kind in {"Require", "StringLiteral", "Var", "InstanceVariable", "BoolLiteral", "Assign"}:
        result = _family("leaf_mapping").map_node(ctx, ref, _MappingAPI(ctx))
    elif kind in {"If", "Unless", "Return", "And", "Or"}:
        result = _family("control_mapping").map_node(ctx, ref, _MappingAPI(ctx))
    elif kind in {"Call", "CallWithBlock", "Block", "NamedArgument"}:
        result = _family("call_mapping").map_node(ctx, ref, _MappingAPI(ctx))
    elif kind in {"NumberLiteral", "ReadInstanceVar", "ExpressionsParen"}:
        result = _family("expression_mapping").map_node(ctx, ref, _MappingAPI(ctx))
    elif kind in {"SelfType", "TypeDeclaration", "TypeAlias", "UnionType"}:
        result = _family("type_mapping").map_node(ctx, ref, _MappingAPI(ctx))
    else:
        raise MappingUnsupported(
            "ConstructorMappingNotImplemented",
            _node_path(ref, "kind"),
            f"no constructor-owned Pin mapping is admitted yet for candidate kind {kind!r}",
        )
    ctx.cache[ref] = result
    _consume_candidate_node(ctx, ref)
    return result


def _encode(value: Any, id_by_object: dict[_PinObject, int]) -> Any:
    if isinstance(value, _PinObject):
        return {"$ref": id_by_object[value], "kind": "ast", "type": value.type_name}
    if isinstance(value, dict):
        return {key: _encode(item, id_by_object) for key, item in value.items()}
    if isinstance(value, list):
        return [_encode(item, id_by_object) for item in value]
    return value


def _serialize(root: _PinObject, schema: dict[str, Any]) -> dict[str, Any]:
    classes = {"Crystal::" + row["name"]: row for row in schema["classes"]}
    objects: list[_PinObject] = []
    ids: dict[_PinObject, int] = {}
    pending = [root]
    while pending:
        current = pending.pop()
        if current in ids:
            continue
        ids[current] = len(objects)
        objects.append(current)
        row = classes[current.type_name]
        parent = row["parent"]
        effective: list[dict[str, Any]] = []
        while parent is not None:
            parent_row = next(item for item in schema["classes"] if item["name"] == parent)
            effective[0:0] = parent_row["direct_fields"]
            parent = parent_row["parent"]
        effective.extend(row["direct_fields"])
        for field in reversed(effective):
            value = current.values.get(field["name"])
            pending.extend(reversed(_walk_objects(value)))
    rows = []
    for object_id, current in enumerate(objects):
        row = classes[current.type_name]
        lineage: list[dict[str, Any]] = []
        chain = []
        parent = row["parent"]
        while parent is not None:
            parent_row = next(item for item in schema["classes"] if item["name"] == parent)
            chain.append(parent_row)
            parent = parent_row["parent"]
        for parent_row in reversed(chain):
            for field in parent_row["direct_fields"]:
                _replace_field(lineage, field)
        for field in row["direct_fields"]:
            _replace_field(lineage, field)
        fields = []
        for field in lineage:
            name = field["name"]
            if name not in current.values:
                raise MappingUnsupported("PinFieldUnaccounted", f"{current.type_name}.{name}", "constructor mapping did not provide a schema field")
            fields.append({"name": name, "value": _encode(current.values[name], ids)})
        rows.append({"id": object_id, "identity_kind": "ast", "type": current.type_name, "fields": fields})
    return {"root": {"$ref": ids[root], "kind": "ast", "type": root.type_name}, "objects": rows}


def _replace_field(target: list[dict[str, Any]], field: dict[str, Any]) -> None:
    for index, prior in enumerate(target):
        if prior["name"] == field["name"]:
            target[index] = field
            return
    target.append(field)


def _walk_objects(value: Any) -> list[_PinObject]:
    result: list[_PinObject] = []
    stack = [value]
    while stack:
        item = stack.pop()
        if isinstance(item, _PinObject):
            result.append(item)
        elif isinstance(item, dict):
            stack.extend(reversed(list(item.values())))
        elif isinstance(item, list):
            stack.extend(reversed(item))
    return result


def _map_authenticated_graph(
    graph: Any,
    source_bytes: bytes,
    pin_schema: dict[str, Any],
    member_path: str,
    source_index: Any,
    named_call_plan: Any | None = None,
) -> MappingResult:
    """Map the admitted constructor subset or raise a typed, tree-free refusal."""
    context = _Context(
        graph, source_bytes, pin_schema, member_path, source_index, named_call_plan,
    )
    try:
        root_node = graph.nodes[graph.root]
        if root_node["kind"] == "Expressions":
            _neutral(root_node, graph.root)
            root = _from_slots(
                context,
                _children(context, graph.root),
                graph.root,
                role=f"Unit.Expressions.from[a0:{graph.root.slot}]",
            )
            _consume_candidate_node(context, graph.root)
        else:
            root = _map_node(context, graph.root)
        tree = _serialize(root, pin_schema)
    except MappingUnsupported as exc:
        raise _mapping_failure_with_accounting(context, exc) from exc

    consumed = tuple(role for role in graph.source_roles if role in context.consumed_roles)
    unconsumed = tuple(role for role in graph.source_roles if role not in context.consumed_roles)
    if unconsumed:
        first = unconsumed[0]
        raise MappingUnsupported(
            "UnconsumedCandidateRole",
            first.role,
            "constructor mapping returned a tree with candidate semantic roles left unexplained",
            consumed,
            tuple(context.generated),
        )
    return MappingResult(tree, consumed, tuple(context.generated))
