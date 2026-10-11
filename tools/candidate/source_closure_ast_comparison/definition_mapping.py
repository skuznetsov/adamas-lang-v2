"""Source and constructor rules for nominal and method definitions."""

from __future__ import annotations

import re
from typing import Any


_METHOD_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*[?!]?\Z")
_METHOD_OPERATOR_NAMES = frozenset({"=="})
_PARAMETER_NAME = re.compile(r"[a-z_][A-Za-z0-9_]*\Z")
_ENUM_CONSTANT = re.compile(rb"[A-Z][A-Za-z0-9_]*\Z")


def _fail(api: Any, ref: Any, code: str, field: str, reason: str) -> None:
    api.unsupported(ref, code, field, reason)


def _closed_end(api: Any, ref: Any) -> tuple[int, int]:
    raw = api.node(ref)["end_span"]
    if type(raw) is not dict or set(raw) != {"revision_ref", "start_byte", "end_byte"}:
        _fail(api, ref, "UnownedDefinitionEnd", "end_span", "definition end_span must be a closed source range")
    start, end = raw["start_byte"], raw["end_byte"]
    if (
        raw["revision_ref"] != "r0"
        or type(start) is not int
        or type(end) is not int
        or not 0 <= start < end <= len(api.source)
        or api.source[start:end] != b"end"
    ):
        _fail(api, ref, "UnownedDefinitionEnd", "end_span", "definition end_span must own the exact source `end` token")
    if api.span(ref)[1] != end:
        _fail(api, ref, "DefinitionEndSpanMismatch", "span", "definition span must end at its authenticated closing `end` token")
    return start, end


def _path(api: Any, ref: Any) -> tuple[int, int]:
    return api.span(ref)


def _visibility_modifier(ctx: Any, ref: Any, api: Any) -> Any:
    """Map the admitted unary Private wrapper around a direct nominal member."""
    node = api.node(ref)
    if type(node["visibility"]) is not str or node["visibility"] != "Private":
        _fail(
            api,
            ref,
            "UnsupportedVisibilityModifier",
            "visibility",
            "only a source-matched Private visibility wrapper is admitted",
        )
    api.neutral(ref, except_fields=("visibility",))

    children = api.children(ref)
    if len(children) != 1:
        _fail(
            api,
            ref,
            "MalformedVisibilityModifier",
            "children",
            "Private visibility wrapper must own exactly one nominal member",
        )
    child_ref = children[0]
    child_kind = api.node(child_ref)["kind"]
    owner_by_child = {"ClassDef": "ModuleDef", "MethodDef": "ClassDef"}
    expected_owner = owner_by_child.get(child_kind)
    if expected_owner is None:
        _fail(
            api,
            ref,
            "UnsupportedVisibilityChild",
            "children",
            "only ClassDef-under-ModuleDef and MethodDef-under-ClassDef Private wrappers are admitted",
        )

    body_ref = api.parent(ref)
    if body_ref is None or api.node(body_ref)["kind"] != "NominalBody":
        _fail(
            api,
            ref,
            "UnsupportedVisibilityOwner",
            "children",
            "Private wrapper must be a direct child of a nominal body",
        )
    owner_ref = api.parent(body_ref)
    if (
        owner_ref is None
        or api.node(owner_ref)["kind"] != expected_owner
        or api.parent(child_ref) != ref
        or api.last_child(owner_ref) != body_ref
    ):
        _fail(
            api,
            ref,
            "UnsupportedVisibilityOwner",
            "children",
            "wrapper, member, and final nominal-body owner must match an admitted direct ownership chain",
        )

    wrapper_start, wrapper_end = api.span(ref)
    child_start, child_end = api.span(child_ref)
    if (
        not wrapper_start < child_start < child_end
        or wrapper_end != child_end
        or api.source[wrapper_start:child_start] != b"private "
    ):
        _fail(
            api,
            ref,
            "VisibilityModifierSourceMismatch",
            "span",
            "wrapper must start at `private ` and end at the exact end of its sole child",
        )

    expression = api.map_node(child_ref)
    return api.object(ref, "VisibilityModifier", {
        **api.base_values(
            ref,
            location_start=wrapper_start,
            end_location=expression.values.get("end_location"),
        ),
        "modifier": api.enum(ref, "Crystal::Visibility", "Visibility", "Private"),
        "exp": expression,
    })


def _source_trivia_without_ast_effects(value: bytes) -> bool:
    """Accept spaces, LF, and ordinary line comments in a nominal gap.

    The pinned full-AST observer sets ``wants_doc=false`` and leaves lexer
    comments disabled, so ordinary comments do not populate AST doc fields.
    Crystal's ``#<loc:...>`` form is a location pragma, not trivia, and is
    rejected. Other bytes are not admitted as source trivia here.
    """
    cursor = 0
    while cursor < len(value):
        byte = value[cursor]
        if byte in (0x20, 0x0A):
            cursor += 1
            continue
        if byte != 0x23 or value.startswith(b"#<loc:", cursor):
            return False
        line_end = value.find(b"\n", cursor)
        if line_end < 0:
            return False
        if any(byte < 0x20 or byte > 0x7E for byte in value[cursor:line_end]):
            return False
        cursor = line_end
    return True


def _enum_source_inventory(api: Any, ref: Any, path_ref: Any, body_ref: Any) -> tuple[str, list[tuple[str, int, int]], int, int]:
    """Read the closed bare-member Enum form directly from bound source bytes."""
    start, end = api.span(ref)
    source = api.source
    line_start = source.rfind(b"\n", 0, start) + 1
    indent = source[line_start:start]
    if indent != b"  ":
        _fail(api, ref, "UnsupportedEnumIndent", "span", "only a direct two-space nominal-body Enum header is admitted")

    header_end = source.find(b"\n", start)
    if header_end < 0:
        _fail(api, ref, "MalformedEnumHeader", "span", "Enum header must end with LF")
    header = source[start:header_end]
    prefix = b"enum "
    if not header.startswith(prefix):
        _fail(api, ref, "UnsupportedEnumHeader", "span", "only a bare `enum Name` header is admitted")
    name_bytes = header[len(prefix):]
    if not _ENUM_CONSTANT.fullmatch(name_bytes):
        _fail(api, ref, "UnsupportedEnumName", "span", "Enum name must be one ASCII constant identifier without a base type or suffix")
    try:
        name = name_bytes.decode("ascii", "strict")
    except UnicodeError:
        _fail(api, ref, "UnsupportedEnumName", "span", "Enum name must be ASCII")

    name_start = start + len(prefix)
    if api.span(path_ref) != (name_start, name_start + len(name_bytes)):
        _fail(api, ref, "EnumNameSourceMismatch", "children", "Enum name Path must own the exact source identifier after `enum `")
    path_node = api.node(path_ref)
    path_children = api.children(path_ref)
    if (
        path_node["kind"] != "Path"
        or path_node["path_is_absolute"] is not False
        or len(path_children) != 1
        or api.node(path_children[0])["kind"] != "PathSegment"
        or api.node(path_children[0])["name"] != name
        or api.span(path_children[0]) != api.span(path_ref)
    ):
        _fail(api, ref, "UnsupportedEnumNamePath", "children", "Enum name must be one non-absolute source-matched PathSegment")

    members: list[tuple[str, int, int]] = []
    seen_names: set[str] = set()
    cursor = header_end + 1
    member_indent = indent + b"  "
    close_start: int | None = None
    close_end: int | None = None
    while cursor < len(source):
        newline = source.find(b"\n", cursor)
        line_end = len(source) if newline < 0 else newline
        line = source[cursor:line_end]
        full_line_end = line_end + (1 if newline >= 0 else 0)
        if line == indent + b"end":
            close_start, close_end = cursor + len(indent), cursor + len(indent) + 3
            if close_end != end or newline < 0:
                _fail(api, ref, "EnumEndSourceMismatch", "end_span", "Enum span must end at its exact source closing `end`")
            break
        if line == b"":
            if newline < 0:
                _fail(api, ref, "MalformedEnumBody", "span", "unterminated blank line inside Enum body")
            cursor = full_line_end
            continue
        if not line.startswith(member_indent):
            _fail(api, ref, "UnsupportedEnumMemberSyntax", "children", "Enum body admits only bare constant member lines and blank lines")
        member_bytes = line[len(member_indent):]
        if not _ENUM_CONSTANT.fullmatch(member_bytes) or newline < 0:
            _fail(api, ref, "UnsupportedEnumMemberSyntax", "children", "Enum members must be bare ASCII constant identifiers on LF-terminated lines")
        try:
            member_name = member_bytes.decode("ascii", "strict")
        except UnicodeError:
            _fail(api, ref, "UnsupportedEnumMemberName", "children", "Enum member names must be ASCII")
        if member_name in seen_names:
            _fail(api, ref, "DuplicateEnumMember", "children", "duplicate bare Enum member names are outside the admitted mapping")
        seen_names.add(member_name)
        member_start = cursor + len(member_indent)
        members.append((member_name, member_start, member_start + len(member_bytes)))
        cursor = full_line_end

    if close_start is None or close_end is None:
        _fail(api, ref, "UnownedDefinitionEnd", "end_span", "Enum body has no exact source closing `end`")
    if close_end != end or api.span(ref) != (start, close_end):
        _fail(api, ref, "EnumSpanMismatch", "span", "Enum span must cover its exact header through closing `end`")
    if not members:
        _fail(api, ref, "EmptyEnumNotAdmitted", "children", "the admitted Enum mapping requires at least one bare member")

    member_refs = api.children(body_ref)
    if len(member_refs) != len(members):
        _fail(api, ref, "EnumMemberInventoryMismatch", "children", "EnumBody must contain every source-authored bare member exactly once")
    for member_ref, (member_name, member_start, member_end) in zip(member_refs, members, strict=True):
        member = api.node(member_ref)
        api.neutral(member_ref, except_fields=("name",))
        if (
            member["kind"] != "EnumMember"
            or member["name"] != member_name
            or api.span(member_ref) != (member_start, member_end)
            or api.source[member_start:member_end] != member_name.encode("ascii")
            or api.children(member_ref)
        ):
            _fail(api, member_ref, "EnumMemberSourceMismatch", "span", "each EnumMember must exactly own its ordered bare source token with no children")
    expected_body_span = (members[0][1], members[-1][2])
    if api.span(body_ref) != expected_body_span:
        _fail(api, body_ref, "EnumBodySpanMismatch", "span", "EnumBody span must equal the first through last authored member token")
    return name, members, close_start, close_end


def _map_enum_member(ctx: Any, ref: Any, api: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("name",))
    enum_body = api.parent(ref)
    enum_ref = api.parent(enum_body) if enum_body is not None else None
    root_body = api.parent(enum_ref) if enum_ref is not None else None
    root_module = api.parent(root_body) if root_body is not None else None
    if (
        enum_body is None
        or api.node(enum_body)["kind"] != "EnumBody"
        or enum_ref is None
        or api.node(enum_ref)["kind"] != "EnumDef"
        or root_body is None
        or api.node(root_body)["kind"] != "NominalBody"
        or root_module is None
        or root_module != ctx.graph.root
        or api.node(root_module)["kind"] != "ModuleDef"
        or api.parent(root_body) != root_module
        or api.last_child(root_module) != root_body
    ):
        _fail(api, ref, "UnsupportedEnumMemberOwner", "children", "EnumMember must belong to an EnumDef under the final NominalBody of the root ModuleDef")
    name = node["name"]
    if type(name) is not str or not _ENUM_CONSTANT.fullmatch(name.encode("ascii", "ignore")) or not name.isascii():
        _fail(api, ref, "UnsupportedEnumMemberName", "name", "Enum member must be one ASCII constant identifier")
    start, end = api.span(ref)
    if end <= start or api.source[start:end] != name.encode("ascii") or api.children(ref):
        _fail(api, ref, "EnumMemberSourceMismatch", "span", "Enum member span must own the exact bare identifier with no children")
    return api.object(ref, "Arg", {
        **api.base_values(ref, location_start=start, location_end=start, name_size=len(name)),
        "name": name,
        "external_name": name,
        "default_value": None,
        "restriction": None,
        "parsed_annotations": None,
    })


def _map_enum_def(ctx: Any, ref: Any, api: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("end_span",))
    if type(node.get("end_span")) is not dict:
        _fail(api, ref, "UnownedDefinitionEnd", "end_span", "EnumDef must carry an exact closed source end span")
    children = api.children(ref)
    if len(children) != 2 or api.node(children[0])["kind"] != "Path" or api.node(children[1])["kind"] != "EnumBody":
        _fail(api, ref, "MalformedEnumDefinition", "children", "EnumDef must own exactly one name Path and one EnumBody")
    path_ref, body_ref = children

    body_owner = api.parent(ref)
    root_module = api.parent(body_owner) if body_owner is not None else None
    if (
        body_owner is None
        or api.node(body_owner)["kind"] != "NominalBody"
        or root_module is None
        or root_module != ctx.graph.root
        or api.node(root_module)["kind"] != "ModuleDef"
        or api.parent(body_owner) != root_module
        or api.last_child(root_module) != body_owner
    ):
        _fail(api, ref, "UnsupportedEnumOwner", "children", "EnumDef must be an ordered direct member of the final NominalBody under the root ModuleDef")
    root_children = api.children(root_module)
    if len(root_children) != 2 or api.node(root_children[0])["kind"] != "Path" or root_children[1] != body_owner:
        _fail(api, ref, "UnsupportedEnumOwner", "children", "root ModuleDef must directly own its final NominalBody")

    name, inventory, close_start, close_end = _enum_source_inventory(api, ref, path_ref, body_ref)
    end_span = node["end_span"]
    if (
        type(end_span) is not dict
        or set(end_span) != {"revision_ref", "start_byte", "end_byte"}
        or end_span.get("revision_ref") != "r0"
        or type(end_span.get("start_byte")) is not int
        or type(end_span.get("end_byte")) is not int
        or (end_span["start_byte"], end_span["end_byte"]) != (close_start, close_end)
    ):
        _fail(api, ref, "UnownedDefinitionEnd", "end_span", "EnumDef end_span must own the exact source `end` token")
    _closed_end(api, ref)

    # Validate source inventory before constructing any Pin objects. The path
    # and each member are mapped only after every authored token is accounted.
    name_path = api.map_node(path_ref)
    mapped_members = [api.map_node(member_ref) for member_ref in api.children(body_ref)]
    api.neutral(body_ref)
    api.consume(body_ref)
    if len(mapped_members) != len(inventory):
        _fail(api, ref, "EnumMemberInventoryMismatch", "children", "mapped Enum members differ from the independently derived source inventory")

    return api.object(ref, "EnumDef", {
        **api.base_values(ref, location_start=api.span(ref)[0], location_end=close_end - 1),
        "name": name_path,
        "members": api.sequence("Array(ASTNode)", mapped_members),
        "base_type": None,
    })


def _map_nominal(ctx: Any, ref: Any, api: Any) -> Any:
    node = api.node(ref)
    kind = node["kind"]
    api.neutral(ref, except_fields=("end_span", "is_struct", "is_abstract"))
    children = api.children(ref)
    if len(children) != 2 or api.node(children[0])["kind"] != "Path" or api.node(children[1])["kind"] != "NominalBody":
        _fail(api, ref, "MalformedNominalDefinition", "children", "nominal definition must own one Path and one NominalBody")
    path_ref, body_ref = children
    name = api.map_node(path_ref)
    body = api.map_node(body_ref)
    name_location = api.location(_path(api, path_ref)[0])
    _, end = _closed_end(api, ref)
    start = api.span(ref)[0]
    path_start, path_end = api.span(path_ref)
    body_start, _ = api.span(body_ref)
    header = api.source[start:path_start]
    if kind == "ModuleDef":
        expected_header = b"module "
    elif node["is_abstract"] is True:
        expected_header = b"abstract class "
    else:
        expected_header = b"class "
    if header != expected_header:
        _fail(api, ref, "UnsupportedNominalHeader", "span", "nominal header spelling is outside the admitted constructor-owned source forms")
    if not _source_trivia_without_ast_effects(api.source[path_end:body_start]):
        _fail(api, ref, "UnsupportedNominalHeaderTail", "children", "nominal gap may contain only spaces, LF, and LF-terminated ordinary comments; superclass, type parameters, location pragmas, and other syntax are not admitted")

    values = {
        **api.base_values(ref, name_location=name_location, location_end=end - 1),
        "name": name,
        "body": body,
    }
    if kind == "ClassDef":
        if node["is_struct"] is not False or type(node["is_abstract"]) is not bool:
            _fail(api, ref, "UnsupportedClassFlags", "is_struct", "only non-struct classes with a source-authenticated abstract flag are admitted")
        values.update({"superclass": None, "type_vars": None, "splat_index": None,
                       "abstract": node["is_abstract"], "struct": node["is_struct"]})
        return api.object(ref, "ClassDef", values)
    if node["is_struct"] is not False or node["is_abstract"] is not False:
        _fail(api, ref, "InvalidModuleFlags", "is_abstract", "ModuleDef cannot carry class flags")
    values.update({"type_vars": None, "splat_index": None})
    return api.object(ref, "ModuleDef", values)


def _parameter(ctx: Any, ref: Any, api: Any) -> Any:
    node = api.node(ref)
    kind = node["kind"]
    if kind not in {"MethodParameter", "InstanceVariableParameter"}:
        _fail(api, ref, "UnsupportedParameterKind", "kind", "only positional and simple instance-variable parameters are admitted")
    api.neutral(ref, except_fields=("name", "name_span"))
    name = node["name"]
    span = node["name_span"]
    if type(name) is not str or not _PARAMETER_NAME.fullmatch(name) or type(span) is not dict or set(span) != {"revision_ref", "start_byte", "end_byte"}:
        _fail(api, ref, "MalformedParameter", "name_span", "parameter name and token span must be explicit")
    name_start, name_end = span["start_byte"], span["end_byte"]
    if span["revision_ref"] != "r0" or type(name_start) is not int or type(name_end) is not int or not 0 <= name_start < name_end <= len(api.source):
        _fail(api, ref, "MalformedParameter", "name_span", "parameter name span is outside the bound source revision")
    token = api.source[name_start:name_end]
    expected_token = (b"@" + api.ascii_bytes(name, ref, "name")) if kind == "InstanceVariableParameter" else api.ascii_bytes(name, ref, "name")
    if token != expected_token:
        _fail(api, ref, "ParameterNameMismatch", "name_span", "parameter name token differs from its exact source spelling")
    if api.span(ref)[0] != name_start:
        _fail(api, ref, "ParameterSpanMismatch", "span", "parameter span must start at its parser-owned name anchor")
    child_refs = api.children(ref)
    if len(child_refs) > 1:
        _fail(api, ref, "UnsupportedParameterSyntax", "children", "default values, annotations, and multiple parameter facts are not admitted")
    restriction = api.map_node(child_refs[0]) if child_refs else None
    _, parameter_end = api.span(ref)
    if child_refs:
        _, restriction_end = api.span(child_refs[0])
        if api.source[name_end:api.span(child_refs[0])[0]] != b" : " or restriction_end != parameter_end:
            _fail(api, ref, "UnsupportedParameterSyntax", "span", "only `name : Type` parameter restrictions are admitted")
    elif parameter_end != name_end:
        _fail(api, ref, "UnsupportedParameterSyntax", "span", "untyped parameter span must equal its name token")

    if kind == "MethodParameter":
        actual_name = name
        if b"@" in token:
            _fail(api, ref, "UnsupportedParameterSyntax", "name_span", "ordinary parameter names cannot contain `@`")
        obj = api.object(ref, "Arg", {
            **api.base_values(ref, location_start=name_start, end_location=None, name_size=len(name)),
            "name": actual_name,
            "external_name": actual_name,
            "default_value": None,
            "restriction": restriction,
            "parsed_annotations": None,
        })
        return obj

    instance_name = "@" + name
    var_name = name
    if not name.replace("_", "a").isalnum() or not name[0].isalpha():
        _fail(api, ref, "UnsupportedInstanceParameterName", "name", "instance-variable parameter requires a simple ASCII identifier")
    return api.object(ref, "Arg", {
        **api.base_values(ref, location_start=name_start, end_location=None, name_size=len(var_name)),
        "name": var_name,
        "external_name": var_name,
        "default_value": None,
        "restriction": restriction,
        "parsed_annotations": None,
    })


def _keyword_separator_arg(ref: Any, api: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref)
    start, end = api.span(ref)
    if (
        node["kind"] != "MethodKeywordSeparator"
        or api.children(ref)
        or end != start + 1
        or api.source[start:end] != b"*"
    ):
        _fail(api, ref, "MalformedMethodKeywordSeparator", "span", "keyword-only separator must be one exact source '*' with no payload or children")
    return api.object(ref, "Arg", {
        **api.base_values(ref, location_start=start, end_location=None, name_size=0),
        "name": "",
        "external_name": "",
        "default_value": None,
        "restriction": None,
        "parsed_annotations": None,
    })


def _horizontal_only(value: bytes) -> bool:
    return all(byte in (0x20, 0x09) for byte in value)


def _keyword_separator_gap(value: bytes) -> bool:
    """Validate the marker's comma corridor without widening other separators."""
    comma = value.find(b",")
    if comma < 0:
        return False
    return _horizontal_only(value[:comma]) and _space_or_empty(value[comma + 1:])


def _signature(ctx: Any, ref: Any, api: Any) -> tuple[list[Any], Any, int | None]:
    node = api.node(ref)
    api.neutral(ref)
    start, end = api.span(ref)
    if end <= start or api.source[start:start + 1] != b"(":
        _fail(api, ref, "UnsupportedMethodSignature", "span", "method signature must begin with a parenthesized argument list")
    source = api.source
    depth = 0
    quote = 0
    escaped = False
    close = None
    for pos in range(start, end):
        byte = source[pos]
        if quote:
            if escaped:
                escaped = False
            elif byte == 0x5C:
                escaped = True
            elif byte == quote:
                quote = 0
            continue
        if byte in (0x22, 0x27):
            quote = byte
        elif byte == 0x28:
            depth += 1
        elif byte == 0x29:
            depth -= 1
            if depth == 0:
                close = pos
                break
    if close is None:
        _fail(api, ref, "UnsupportedMethodSignature", "span", "method signature has no balanced closing parenthesis")
    child_refs = api.children(ref)
    return_type_ref = None
    if child_refs and api.node(child_refs[-1])["kind"] == "Path" and api.span(child_refs[-1])[0] > close:
        return_type_ref = child_refs.pop()
        type_start, type_end = api.span(return_type_ref)
        if source[close + 1:type_start] != b" : " or type_end != end:
            _fail(api, ref, "UnsupportedReturnTypeSyntax", "children", "only a direct `) : Type` return restriction is admitted")
    elif source[close + 1:end]:
        _fail(api, ref, "UnsupportedReturnTypeSyntax", "span", "candidate return type is not represented by one trailing Path")
    if any(api.span(param)[0] < start + 1 or api.span(param)[1] > close for param in child_refs):
        _fail(api, ref, "MalformedMethodSignature", "children", "parameter children must lie inside the parenthesized list")
    previous_end = start + 1
    args: list[Any] = []
    splat_index: int | None = None
    previous_was_separator = False
    for index, param_ref in enumerate(child_refs):
        param_start, param_end = api.span(param_ref)
        kind = api.node(param_ref)["kind"]
        if kind == "MethodKeywordSeparator":
            if splat_index is not None or index == len(child_refs) - 1:
                _fail(api, param_ref, "MalformedMethodKeywordSeparator", "children", "keyword-only separator must occur once before a named parameter")
            if args and source[previous_end:param_start] != b", ":
                _fail(api, ref, "UnsupportedParameterSeparator", "children", "only a single comma-space parameter separator is admitted before the keyword-only marker")
            if not args and not _space_or_empty(source[previous_end:param_start]):
                _fail(api, ref, "UnsupportedParameterSeparator", "children", "parameter list prefix is not source trivia")
            args.append(_keyword_separator_arg(param_ref, api))
            splat_index = len(args) - 1
            api.consume(param_ref)
            previous_end = param_end
            previous_was_separator = True
            continue
        if previous_was_separator:
            if not _keyword_separator_gap(source[previous_end:param_start]):
                _fail(api, ref, "UnsupportedParameterSeparator", "children", "keyword-only marker must be followed by horizontal trivia, one comma, and admitted parameter whitespace")
        elif args and source[previous_end:param_start] != b", ":
            _fail(api, ref, "UnsupportedParameterSeparator", "children", "only a single comma-space parameter separator is admitted")
        elif not args and not _space_or_empty(source[previous_end:param_start]):
            _fail(api, ref, "UnsupportedParameterSeparator", "children", "parameter list prefix is not source trivia")
        args.append(_parameter(ctx, param_ref, api))
        api.consume(param_ref)
        previous_end = param_end
        previous_was_separator = False
    if not _space_or_empty(source[previous_end:close]):
        _fail(api, ref, "UnsupportedParameterSeparator", "span", "parameter list suffix is not source trivia")
    return args, api.map_node(return_type_ref) if return_type_ref is not None else None, splat_index


def _space_or_empty(value: bytes) -> bool:
    return all(byte in (0x20, 0x0A) for byte in value)


def _method_self(ctx: Any, ref: Any, api: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("value",))
    start, end = api.span(ref)
    if node["value"] != "self" or api.source[start:end] != b"self" or api.children(ref):
        _fail(api, ref, "UnsupportedMethodReceiver", "value", "only the exact `self` method receiver is admitted")
    return api.object(ref, "Var", {
        **api.base_values(ref, location_start=start, location_end=end - 1, name_size=len(b"self")),
        "name": "self",
    })


def _generated_ivar_assignment(ctx: Any, ref: Any, api: Any) -> Any:
    node = api.node(ref)
    name = node["name"]
    location = api.location(api.span(ref)[0])
    target = api.object(ref, "InstanceVar", {
        **api.base_values(ref, location_start=api.span(ref)[0], end_location=None, name_size=len(name) + 1),
        "name": "@" + name,
    })
    value = api.object(ref, "Var", {
        **api.base_values(ref, location_start=api.span(ref)[0], end_location=None, name_size=len(name)),
        "name": name,
    })
    assignment = api.object(ref, "Assign", {
        **api.base_values(ref, location_start=api.span(ref)[0], end_location=None),
        "target": target,
        "value": value,
    })
    # The source parser gives each of the three synthetic nodes the same
    # parameter anchor; no node receives an authored end location.
    target.values["location"] = location
    value.values["location"] = location
    assignment.values["location"] = location
    api.record_generated("Crystal::InstanceVar", f"InstanceVariableParameter[{ref.slot}].target", (ref,))
    api.record_generated("Crystal::Var", f"InstanceVariableParameter[{ref.slot}].value", (ref,))
    api.record_generated("Crystal::Assign", f"InstanceVariableParameter[{ref.slot}].assignment", (ref,))
    return assignment


def _method(ctx: Any, ref: Any, api: Any) -> Any:
    node = api.node(ref)
    api.neutral(ref, except_fields=("name", "name_span", "end_span", "is_abstract"))
    children = api.children(ref)
    receiver_ref = children[0] if children and api.node(children[0])["kind"] == "MethodSelfReceiver" else None
    rest = children[1:] if receiver_ref is not None else children
    if len(rest) != 2 or api.node(rest[0])["kind"] != "MethodSignature" or api.node(rest[1])["kind"] != "MethodBody":
        _fail(api, ref, "MalformedMethodDefinition", "children", "method must own an optional self receiver, one signature, and one body")
    signature_ref, body_ref = rest
    name = node["name"]
    name_span = node["name_span"]
    if type(name) is not str or type(name_span) is not dict or set(name_span) != {"revision_ref", "start_byte", "end_byte"}:
        _fail(api, ref, "MalformedMethodName", "name_span", "method name and token span must be explicit")
    name_start, name_end = name_span["start_byte"], name_span["end_byte"]
    if (
        name_span["revision_ref"] != "r0"
        or type(name_start) is not int
        or type(name_end) is not int
        or not 0 <= name_start < name_end <= len(api.source)
        or not (_METHOD_NAME.fullmatch(name) or name in _METHOD_OPERATOR_NAMES)
        or api.source[name_start:name_end] != api.ascii_bytes(name, ref, "name")
    ):
        _fail(api, ref, "MethodNameMismatch", "name_span", "method name span must own its exact source token")
    start, end = api.span(ref)
    end_start, end_end = _closed_end(api, ref)
    if type(node["is_abstract"]) is not bool:
        _fail(api, ref, "MalformedMethodFlag", "is_abstract", "method abstract flag must be boolean")
    if node["is_abstract"] is not False:
        _fail(api, ref, "UnsupportedAbstractMethod", "is_abstract", "the admitted ordinary `def` header cannot set abstract=true")
    if api.source[start:start + 4] != b"def ":
        _fail(api, ref, "UnsupportedMethodHeader", "span", "only ordinary `def` headers are admitted")
    if receiver_ref is not None:
        receiver = _method_self(ctx, receiver_ref, api)
        receiver_start, receiver_end = api.span(receiver_ref)
        if api.source[start + 4:receiver_start] or api.source[receiver_end:name_start] != b".":
            _fail(api, ref, "UnsupportedMethodReceiver", "children", "self receiver must be written as `def self.name`")
        api.consume(receiver_ref)
    else:
        receiver = None
        if api.source[start + 4:name_start]:
            _fail(api, ref, "UnsupportedMethodHeader", "name_span", "method name must immediately follow `def `")
    if name_end > end_start:
        _fail(api, ref, "MalformedMethodName", "name_span", "method name must precede the closing end")

    signature_start, signature_end = api.span(signature_ref)
    if signature_start != name_end:
        _fail(api, ref, "UnsupportedMethodHeader", "children", "signature must immediately follow the source-owned method name")
    body_start, body_end = api.span(body_ref)
    if not _space_lf(api.source[signature_end:body_start], require_line_break=True):
        _fail(api, ref, "UnsupportedMethodHeaderTail", "children", "only whitespace and line breaks may separate signature from method body")
    if not _space_lf(api.source[body_end:end_start], require_line_break=True):
        _fail(api, ref, "UnsupportedMethodBodyTail", "children", "only whitespace and line breaks may separate body from the closing `end`")

    if signature_start == signature_end:
        if receiver_ref is not None or api.children(signature_ref):
            _fail(
                api,
                signature_ref,
                "UnsupportedMethodSignature",
                "span",
                "an empty signature is admitted only for a receiver-free method with no source-authored parentheses",
            )
        api.neutral(signature_ref)
        args, return_type, splat_index = [], None, None
    else:
        args, return_type, splat_index = _signature(ctx, signature_ref, api)
    api.consume(signature_ref)
    api.neutral(body_ref)
    body_children = api.children(body_ref)
    ivar_parameters = [param_ref for param_ref in api.children(signature_ref)
                       if api.node(param_ref)["kind"] == "InstanceVariableParameter"]
    if ivar_parameters:
        if not body_children:
            _fail(api, body_ref, "EmptyGeneratedMethodBodyNotAdmitted", "children", "generated parameter assignments require a source-present method body")
        slot_start, slot_end = api.ordered_slot_span(body_children, body_ref)
        authored_refs = body_children
        if len(body_children) == 1 and api.node(body_children[0])["kind"] == "Expressions":
            expressions_ref = body_children[0]
            api.neutral(expressions_ref)
            expression_refs = api.children(expressions_ref)
            expression_start, expression_end = api.ordered_slot_span(expression_refs, expressions_ref)
            if (
                len(expression_refs) < 2
                or (expression_start, expression_end) != (slot_start, slot_end)
                or api.span(expressions_ref) != (slot_start, slot_end)
            ):
                _fail(api, expressions_ref, "UnprovedGeneratedBodyElision", "span", "only a source-exact unwrapped method-body Expressions slot may be elided for generated parameter assignments")
            # parse_def_helper concatenates the top-level `body.expressions`
            # before applying Expressions.from. Only this direct, source-span-
            # exact body slot is elided; nested Expressions remain authored.
            authored_refs = expression_refs
        generated = [_generated_ivar_assignment(ctx, param_ref, api) for param_ref in ivar_parameters]
        authored = [api.map_node(item) for item in authored_refs]
        if len(body_children) == 1 and api.node(body_children[0])["kind"] == "Expressions":
            api.consume(body_children[0])
        expressions = generated + authored
        if len(expressions) == 1:
            body = expressions[0]
            api.ctx.cache[body_ref] = body
        else:
            body = api.object(body_ref, "Expressions", {
                **api.base_values(body_ref, end_location=None),
                "expressions": api.sequence("Array(ASTNode)", expressions),
                "keyword": api.enum(body_ref, "Crystal::Expressions::Keyword", "Keyword", "None"),
            })
            body.values["location"] = expressions[0].values.get("location")
            body.values["end_location"] = expressions[-1].values.get("end_location")
            api.record_generated("Crystal::Expressions", f"MethodBody.Expressions.from[a0:{body_ref.slot}]", (body_ref,))
        body.values["location"] = api.location(body_start)
        body.values["end_location"] = api.location(body_end - 1) if body_end > body_start else None
    else:
        body = api.map_node(body_ref)
    api.consume(body_ref)

    flags = _source_proven_neutral_method_flags(api, body_ref)
    values = {
        **api.base_values(ref, name_size=len(api.ascii_bytes(name, ref, "name")),
                          name_location=api.location(name_start), location_end=end_end - 1),
        "free_vars": None,
        "receiver": receiver,
        "name": name,
        "args": api.sequence("Array(Arg)", args),
        "double_splat": None,
        "body": body,
        "block_arg": None,
        "return_type": return_type,
        "block_arity": None,
        "splat_index": splat_index,
        "macro_def": False,
        **flags,
        "abstract": node["is_abstract"],
    }
    return api.object(ref, "Def", values)


def _space_lf(value: bytes, *, require_line_break: bool) -> bool:
    return all(byte in (0x20, 0x0A) for byte in value) and (not require_line_break or b"\n" in value)


def _source_proven_neutral_method_flags(api: Any, body_ref: Any) -> dict[str, bool]:
    """Admit source-checked ordinary forms whose parser-state flags stay false.

    Crystal writes the three special call flags only in its implicit-call
    parser path, and writes special-variable/block-argument state separately.
    Call forms listed here have already passed their family mapper's
    constructor and source-corridor checks. Special names, nested definitions,
    and special variables remain outside this inference rule.
    """
    neutral_call_forms = {
        "Receiver",
        "ReceiverParenthesized",
        "Operator",
        "ImplicitArguments",
        "ParenthesizedDirect",
        "IndexWrite",
    }
    stack = list(reversed(api.children(body_ref)))
    seen: set[Any] = set()
    while stack:
        current = stack.pop()
        if current in seen:
            continue
        seen.add(current)
        node = api.node(current)
        kind = node["kind"]
        if kind in {"MethodDef", "ClassDef", "ModuleDef"}:
            _fail(api, current, "NestedDefinitionStateNotAdmitted", "kind", "method parser-state inference does not cross nested definitions")
        if kind == "Call":
            if node["call_form"] not in neutral_call_forms:
                _fail(api, current, "UnprovedMethodCallState", "call_form", "call form is outside the source-checked neutral parser-state roster")
            if node["name"] in {"super", "initialize", "previous_def"}:
                _fail(api, current, "SpecialMethodCallStateNotAdmitted", "name", "special parser-state call names require their own source rule")
        if kind == "Var" and isinstance(node["name"], str) and node["name"].startswith("$"):
            _fail(api, current, "SpecialVariableStateNotAdmitted", "name", "special-variable assignment state is not admitted")
        if kind == "Var" and node["name"] in {"initialize", "previous_def", "super"}:
            _fail(api, current, "SpecialMethodCallStateNotAdmitted", "name", "special parser-state names are not admitted as Var nodes")
        stack.extend(reversed(api.children(current)))
    return {
        "calls_super": False,
        "calls_initialize": False,
        "calls_previous_def": False,
        "uses_block_arg": False,
        "assigns_special_var": False,
    }


def map_node(ctx: Any, ref: Any, api: Any) -> Any:
    kind = api.node(ref)["kind"]
    if kind == "VisibilityModifier":
        return _visibility_modifier(ctx, ref, api)
    if kind in {"ClassDef", "ModuleDef"}:
        return _map_nominal(ctx, ref, api)
    if kind == "EnumDef":
        return _map_enum_def(ctx, ref, api)
    if kind == "EnumMember":
        return _map_enum_member(ctx, ref, api)
    if kind == "MethodDef":
        return _method(ctx, ref, api)
    if kind == "MethodSelfReceiver":
        return _method_self(ctx, ref, api)
    if kind in {"MethodParameter", "InstanceVariableParameter"}:
        return _parameter(ctx, ref, api)
    _fail(api, ref, "ConstructorMappingNotImplemented", "kind", f"no definition mapping is admitted for candidate kind {kind!r}")
