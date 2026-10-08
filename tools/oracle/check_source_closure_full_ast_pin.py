#!/usr/bin/env python3
"""Pure offline checks for the source-bound Pin full-AST wire contract.

This checks the compact schema, generated dispatch table, source bindings, and
synthetic wire discriminators. It does not run Crystal, prove parser coverage,
or establish Pin/candidate parity.
"""

from __future__ import annotations

import copy
import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
SCHEMA_PATH = ROOT / "tools/oracle/pin_full_ast_projection/schema-v1.json"
SCHEMA_CR = ROOT / "tools/oracle/pin_full_ast_projection/schema.cr"
VALUES_CR = ROOT / "tools/oracle/pin_full_ast_projection/values.cr"
GRAPH_CR = ROOT / "tools/oracle/pin_full_ast_projection/graph.cr"
OBSERVER_CR = ROOT / "tools/oracle/source_closure_full_ast_pin.cr"

PASS_COUNT = 0


class ProjectionUnsupported(Exception):
    pass


def check(condition: bool, message: str) -> None:
    global PASS_COUNT
    if not condition:
        raise AssertionError(message)
    PASS_COUNT += 1


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_schema() -> tuple[dict[str, Any], bytes]:
    raw = SCHEMA_PATH.read_bytes()
    return json.loads(raw), raw


def effective_fields(schema: dict[str, Any]) -> dict[str, list[dict[str, Any]]]:
    classes = {"Crystal::" + item["name"]: item for item in schema["classes"]}
    resolved: dict[str, list[dict[str, Any]]] = {}
    active: set[str] = set()

    def resolve(name: str) -> list[dict[str, Any]]:
        if name in resolved:
            return resolved[name]
        if name in active:
            raise AssertionError(f"inheritance cycle at {name}")
        active.add(name)
        record = classes[name]
        parent = "Crystal::" + record["parent"] if record["parent"] else None
        fields = list(resolve(parent)) if parent else []
        names = [field["name"] for field in fields]
        for field in record["direct_fields"]:
            check(field["declared_by"] == record["name"], f"{name}.{field['name']} direct owner mismatch")
            field_name = field["name"]
            if field_name in names:
                fields[names.index(field_name)] = field
            else:
                names.append(field_name)
                fields.append(field)
        active.remove(name)
        resolved[name] = fields
        return fields

    for name in classes:
        resolve(name)
    return resolved


def direct_declared_types(schema: dict[str, Any]) -> set[str]:
    return {
        field["declared_type"]
        for klass in schema["classes"]
        for field in klass["direct_fields"]
    }


def inline_entry_record_name(owner: str, field_name: str) -> str:
    """Resolve only the source-declared AST value-record owner/field pairs."""
    if owner == "Crystal::HashLiteral" and field_name in {"entries", "of"}:
        return "Crystal::HashLiteral::Entry"
    if owner == "Crystal::NamedTupleLiteral" and field_name == "entries":
        return "Crystal::NamedTupleLiteral::Entry"
    raise ProjectionUnsupported(f"unclassified Entry context {owner}.{field_name}")


def expected_runtime_type(type_name: str, owner: str, field_name: str) -> str:
    if type_name == "Entry":
        # Keep the source declaration token intact. The owner+field pair selects
        # an inline value record in map_value_type; Entry is not a graph ref.
        inline_entry_record_name(owner, field_name)
        return type_name
    class_names = {item["name"] for item in SCHEMA["classes"]}
    short_name = type_name.removeprefix("Crystal::")
    if short_name in class_names:
        return "Crystal::" + short_name
    if type_name in {"ASTNode", "ASTNode?"}:
        return "Crystal::ASTNode"
    aliases = {
        "Arg": "Crystal::Arg",
        "AsmOperand": "Crystal::AsmOperand",
        "Block": "Crystal::Block",
        "Call": "Crystal::Call",
        "Def": "Crystal::Def",
        "Expressions": "Crystal::Expressions",
        "NamedArgument": "Crystal::NamedArgument",
        "Path": "Crystal::Path",
        "Rescue": "Crystal::Rescue",
        "Var": "Crystal::Var",
        "When": "Crystal::When",
        "Annotation": "Crystal::Annotation",
    }
    if type_name in aliases:
        return aliases[type_name]
    return type_name


def class_is_a(schema: dict[str, Any], actual: str, expected: str) -> bool:
    if expected == "Crystal::ASTNode":
        return actual in {"Crystal::" + item["name"] for item in schema["classes"] if not item["abstract"]}
    classes = {"Crystal::" + item["name"]: item for item in schema["classes"]}
    cursor = actual
    while cursor in classes:
        if cursor == expected:
            return True
        parent = classes[cursor]["parent"]
        cursor = "Crystal::" + parent if parent else ""
    return False


def map_value_type(
    schema: dict[str, Any],
    owner: str,
    field_name: str,
    declared: str,
    value: Any,
    rows: list[dict[str, Any]],
    path: str,
    declaring_class: str | None = None,
) -> None:
    optional = declared.endswith("?")
    base = declared[:-1] if optional else declared
    if value is None:
        if optional or base == "Nil":
            return
        raise ProjectionUnsupported(f"{path}: null for non-optional {declared}")

    if base == "Nil":
        raise ProjectionUnsupported(f"{path}: non-null value for Nil")
    if base == "Bool":
        if type(value) is not bool:
            raise ProjectionUnsupported(f"{path}: expected Bool")
        return
    if base == "Int32":
        if type(value) is not int or not -(2**31) <= value < 2**31:
            raise ProjectionUnsupported(f"{path}: expected Int32")
        return
    if base == "String":
        if not isinstance(value, str):
            raise ProjectionUnsupported(f"{path}: expected String")
        return
    if base == "Char":
        if not (isinstance(value, dict) and set(value) == {"$char"} and type(value["$char"]) is int):
            raise ProjectionUnsupported(f"{path}: expected tagged Char codepoint")
        codepoint = value["$char"]
        if not 0 <= codepoint <= 0x10FFFF or 0xD800 <= codepoint <= 0xDFFF:
            raise ProjectionUnsupported(f"{path}: invalid Unicode scalar")
        return
    if base.endswith(")") and base.startswith("Array("):
        if not isinstance(value, dict) or set(value) != {"$sequence", "items"} or value["$sequence"] != declared or not isinstance(value["items"], list):
            raise ProjectionUnsupported(f"{path}: malformed ordered sequence")
        element_type = base[6:-1]
        resolved = expected_runtime_type(element_type, owner, field_name)
        for index, item in enumerate(value["items"]):
            map_value_type(schema, owner, field_name, resolved, item, rows, f"{path}[{index}]", declaring_class)
        return
    if base.startswith("Hash(") and base.endswith(")"):
        if not isinstance(value, dict) or set(value) != {"$map", "entries"} or value["$map"] != declared or not isinstance(value["entries"], list):
            raise ProjectionUnsupported(f"{path}: malformed ordered map entries")
        key_type, value_type = base[5:-1].split(", ", 1)
        key_type = expected_runtime_type(key_type, owner, field_name)
        value_type = expected_runtime_type(value_type, owner, field_name)
        for ordinal, entry in enumerate(value["entries"]):
            if not isinstance(entry, dict) or list(entry) != ["key", "value"]:
                raise ProjectionUnsupported(f"{path}.entries[{ordinal}]: malformed map entry")
            map_value_type(schema, owner, field_name, key_type, entry["key"], rows, f"{path}.entries[{ordinal}].key", declaring_class)
            map_value_type(schema, owner, field_name, value_type, entry["value"], rows, f"{path}.entries[{ordinal}].value", declaring_class)
        return
    if base == "Entry":
        record_name = inline_entry_record_name(owner, field_name)
        if not isinstance(value, dict) or set(value) != {"$record", "fields"} or value["$record"] != record_name:
            raise ProjectionUnsupported(f"{path}: malformed {record_name}")
        fields = value["fields"]
        entry_names = ["key", "value"]
        if not isinstance(fields, list) or len(fields) != len(entry_names) or any(
            not isinstance(item, dict) or set(item) != {"name", "value"} or item["name"] != expected
            for item, expected in zip(fields, entry_names, strict=True)
        ):
            raise ProjectionUnsupported(f"{path}: wrong {record_name} field order")
        if record_name == "Crystal::HashLiteral::Entry":
            map_value_type(schema, owner, field_name, "ASTNode", fields[0]["value"], rows, path + ".key", declaring_class)
        else:
            map_value_type(schema, owner, field_name, "String", fields[0]["value"], rows, path + ".key", declaring_class)
        map_value_type(schema, owner, field_name, "ASTNode", fields[1]["value"], rows, path + ".value", declaring_class)
        return
    if base == "Location":
        if not isinstance(value, dict) or value.get("$record") != "Crystal::Location" or set(value) != {"$record", "fields"}:
            raise ProjectionUnsupported(f"{path}: malformed Crystal::Location record")
        location_fields = value["fields"]
        location_names = ["filename", "line_number", "column_number"]
        if not isinstance(location_fields, list) or len(location_fields) != len(location_names) or any(
            not isinstance(item, dict) or set(item) != {"name", "value"} or item["name"] != expected
            for item, expected in zip(location_fields, location_names, strict=True)
        ):
            raise ProjectionUnsupported(f"{path}: wrong Crystal::Location field order")
        filename = location_fields[0]["value"]
        if filename is not None and not isinstance(filename, str):
            validate_ref(filename, rows, path + ".filename", expected="Crystal::VirtualFile")
        for item in location_fields[1:]:
            if type(item["value"]) is not int or not -(2**31) <= item["value"] < 2**31:
                raise ProjectionUnsupported(f"{path}.{item['name']}: expected coordinate Int32")
        return
    enum = enum_for_declared_type(schema, base, declaring_class)
    if enum is not None:
        if not isinstance(value, dict) or value.get("$enum") != enum["name"] or value.get("declared_type") != declared:
            raise ProjectionUnsupported(f"{path}: malformed {enum['name']} enum")
        if enum.get("flags"):
            if set(value) != {"$enum", "declared_type", "names", "value"} or type(value["value"]) is not int or not isinstance(value["names"], list):
                raise ProjectionUnsupported(f"{path}: malformed flags enum")
            raw = value["value"]
            if raw < 0 or raw > (2**64 - 1) or any(type(name) is not str for name in value["names"]):
                raise ProjectionUnsupported(f"{path}: malformed flags enum value or names")
            known_mask = 0
            expected_names = []
            for variant in enum["variants"]:
                variant_value = variant["value"]
                known_mask |= variant_value
                if raw & variant_value == variant_value:
                    expected_names.append(variant["name"])
            if raw & ~known_mask:
                raise ProjectionUnsupported(f"{path}: unknown flag bit")
            if value["names"] != expected_names:
                raise ProjectionUnsupported(f"{path}: flags names do not match exact schema alias order")
            return
        if set(value) != {"$enum", "declared_type", "name", "value"}:
            raise ProjectionUnsupported(f"{path}: malformed enum member")
        known = {item["name"]: item["value"] for item in enum["variants"]}
        if type(value["name"]) is not str or type(value["value"]) is not int or value["name"] not in known or value["value"] != known[value["name"]]:
            raise ProjectionUnsupported(f"{path}: unknown enum member/value")
        return

    actual_ref_type = expected_runtime_type(base, owner, field_name)
    if actual_ref_type.startswith("Crystal::") or actual_ref_type == "Crystal::ASTNode":
        validate_ref(value, rows, path, expected=actual_ref_type)
        return
    raise ProjectionUnsupported(f"{path}: no encoding contract for {declared}")


def enum_for_type(schema: dict[str, Any], type_name: str) -> dict[str, Any] | None:
    domains = {item["name"]: item for item in schema["enum_domains"]}
    canonical = type_name
    alias = next((item for item in schema.get("enum_aliases", []) if item["qualified_type"] == canonical), None)
    if alias is not None:
        canonical = alias["canonical_domain"]
    elif type_name == "Keyword":
        canonical = "Crystal::Expressions::Keyword"
    elif type_name == "Regex::CompileOptions":
        canonical = "Regex::Options"
    elif not type_name.startswith("Crystal::"):
        candidate = "Crystal::" + type_name
        if candidate in domains:
            canonical = candidate
    return domains.get(canonical)


def enum_for_declared_type(schema: dict[str, Any], type_name: str, declaring_class: str | None) -> dict[str, Any] | None:
    """Resolve nested enum names in the lexical owner recorded by the field schema."""
    type_name = type_name[:-1] if type_name.endswith("?") else type_name
    if declaring_class is not None:
        lexical_owner = declaring_class if declaring_class.startswith("Crystal::") else "Crystal::" + declaring_class
        nested = enum_for_type(schema, lexical_owner + "::" + type_name)
        if nested is not None:
            return nested
    return enum_for_type(schema, type_name)


def validate_ref(value: Any, rows: list[dict[str, Any]], path: str, expected: str | None = None) -> int:
    if not isinstance(value, dict) or set(value) != {"$ref", "kind", "type"}:
        raise ProjectionUnsupported(f"{path}: malformed typed reference")
    ref_id = value["$ref"]
    if type(ref_id) is not int or not 0 <= ref_id < len(rows):
        raise ProjectionUnsupported(f"{path}: dangling reference")
    target = rows[ref_id]
    if value["kind"] != target["identity_kind"] or value["type"] != target["type"]:
        raise ProjectionUnsupported(f"{path}: reference type/kind mismatch")
    if expected and not class_is_a(SCHEMA, value["type"], expected):
        if expected == "Crystal::VirtualFile" and value["type"] == expected and value["kind"] == "virtual_file":
            return ref_id
        raise ProjectionUnsupported(f"{path}: {value['type']} does not satisfy {expected}")
    return ref_id


def iter_refs(value: Any, path: str, owner_field: str, refs: list[tuple[int, str, str]]) -> None:
    if isinstance(value, dict):
        if "$ref" in value:
            refs.append((value["$ref"], owner_field, path))
        else:
            for key, nested in value.items():
                iter_refs(nested, f"{path}.{key}", owner_field, refs)
    elif isinstance(value, list):
        for index, nested in enumerate(value):
            iter_refs(nested, f"{path}[{index}]", owner_field, refs)


def validate_cycles(rows: list[dict[str, Any]]) -> None:
    graph: dict[int, list[tuple[int, str, str]]] = {i: [] for i in range(len(rows))}
    for i, row in enumerate(rows):
        for field in row["fields"]:
            iter_refs(field["value"], f"objects[{i}].{field['name']}", field["name"], graph[i])

    # Iterative Kosaraju traversal classifies every edge occurrence inside a
    # strongly connected component. The only admitted cycle is exactly one
    # Call.block forward edge plus its reciprocal Block.call identity edge.
    reverse: dict[int, list[int]] = {i: [] for i in range(len(rows))}
    for owner_id, outgoing in graph.items():
        for target_id, _, _ in outgoing:
            reverse[target_id].append(owner_id)

    visited: set[int] = set()
    finish_order: list[int] = []
    for node in range(len(rows)):
        if node in visited:
            continue
        visited.add(node)
        frames = [(node, 0)]
        while frames:
            current, next_index = frames[-1]
            outgoing = graph[current]
            if next_index >= len(outgoing):
                frames.pop()
                finish_order.append(current)
                continue

            target, _, _ = outgoing[next_index]
            frames[-1] = (current, next_index + 1)
            if target not in visited:
                visited.add(target)
                frames.append((target, 0))

    assigned: set[int] = set()
    for start in reversed(finish_order):
        if start in assigned:
            continue
        component: list[int] = []
        work = [start]
        assigned.add(start)
        while work:
            current = work.pop()
            component.append(current)
            for source in reverse[current]:
                if source not in assigned:
                    assigned.add(source)
                    work.append(source)

        members = set(component)
        internal_edges = [
            (owner_id, target_id, field_name, path)
            for owner_id in component
            for target_id, field_name, path in graph[owner_id]
            if target_id in members
        ]
        cyclic = len(component) > 1 or any(owner == target for owner, target, _, _ in internal_edges)
        if not cyclic:
            continue

        call_ids = [node_id for node_id in component if rows[node_id]["type"] == "Crystal::Call"]
        block_ids = [node_id for node_id in component if rows[node_id]["type"] == "Crystal::Block"]
        admissible_pair = len(component) == 2 and len(call_ids) == 1 and len(block_ids) == 1 and len(internal_edges) == 2
        if admissible_pair:
            call_id = call_ids[0]
            block_id = block_ids[0]
            expected_edges = {
                (call_id, block_id, "block", f"objects[{call_id}].block"),
                (block_id, call_id, "call", f"objects[{block_id}].call"),
            }
            admissible_pair = set(internal_edges) == expected_edges
        if not admissible_pair:
            context = internal_edges[0][3] if internal_edges else f"objects[{start}]"
            raise ProjectionUnsupported(
                f"{context}: unclassified identity-reference cycle component {sorted(component)} "
                f"with {len(internal_edges)} internal edge occurrences"
            )


def validate_wire(tree: dict[str, Any], schema: dict[str, Any], effective: dict[str, list[dict[str, Any]]]) -> None:
    if not isinstance(tree, dict) or set(tree) != {"root", "objects"} or not isinstance(tree["objects"], list):
        raise ProjectionUnsupported("wire root malformed")
    rows = tree["objects"]
    for index, row in enumerate(rows):
        if not isinstance(row, dict) or set(row) != {"id", "identity_kind", "type", "fields"}:
            raise ProjectionUnsupported(f"objects[{index}]: malformed row")
        if row["id"] != index or type(row["id"]) is not int:
            raise ProjectionUnsupported(f"objects[{index}]: non-dense identity ID")
        if row["identity_kind"] == "ast":
            if row["type"] not in effective or not any("Crystal::" + k["name"] == row["type"] and not k["abstract"] for k in schema["classes"]):
                raise ProjectionUnsupported(f"objects[{index}]: unknown AST kind {row['type']}")
            expected_fields = effective[row["type"]]
        elif row["identity_kind"] == "virtual_file" and row["type"] == "Crystal::VirtualFile":
            expected_fields = [
                {"name": "macro", "declared_type": "Crystal::Macro"},
                {"name": "source", "declared_type": "String"},
                {"name": "expanded_location", "declared_type": "Location?"},
            ]
        else:
            raise ProjectionUnsupported(f"objects[{index}]: unknown identity kind/type {row['identity_kind']} {row['type']}")
        fields = row["fields"]
        if not isinstance(fields, list) or len(fields) != len(expected_fields):
            raise ProjectionUnsupported(f"objects[{index}].fields: missing or extra field")
        for field, expected in zip(fields, expected_fields, strict=True):
            if not isinstance(field, dict) or set(field) != {"name", "value"} or field["name"] != expected["name"]:
                raise ProjectionUnsupported(f"objects[{index}].fields: unknown/reordered field {field!r}")
            declared = expected.get("declared_type", "")
            map_value_type(
                schema,
                row["type"],
                field["name"],
                declared,
                field["value"],
                rows,
                f"objects[{index}].{field['name']}",
                expected.get("declared_by"),
            )
    root_id = validate_ref(tree["root"], rows, "root")
    if tree["root"]["kind"] != "ast":
        raise ProjectionUnsupported("root must be an AST reference")
    reachable: set[int] = set()
    refs_by_row: list[list[tuple[int, str, str]]] = [[] for _ in rows]
    for index, row in enumerate(rows):
        for field in row["fields"]:
            iter_refs(field["value"], f"objects[{index}].{field['name']}", field["name"], refs_by_row[index])
    work = [root_id]
    while work:
        current = work.pop()
        if current in reachable:
            continue
        reachable.add(current)
        work.extend(target for target, _, _ in refs_by_row[current])
    if reachable != set(range(len(rows))):
        raise ProjectionUnsupported("identity table contains unreachable objects")
    validate_reciprocal_rows(rows)
    validate_cycles(rows)


def validate_reciprocal_rows(rows: list[dict[str, Any]]) -> None:
    for index, row in enumerate(rows):
        by_name = {field["name"]: field["value"] for field in row["fields"]}
        if row["type"] == "Crystal::Call" and by_name.get("block") is not None:
            block_id = validate_ref(by_name["block"], rows, f"objects[{index}].block", "Crystal::Block")
            other = {field["name"]: field["value"] for field in rows[block_id]["fields"]}
            if other.get("call") is None or validate_ref(other["call"], rows, f"objects[{block_id}].call", "Crystal::Call") != index:
                raise ProjectionUnsupported(f"objects[{index}].block.call: not reciprocal")
        if row["type"] == "Crystal::Block" and by_name.get("call") is not None:
            call_id = validate_ref(by_name["call"], rows, f"objects[{index}].call", "Crystal::Call")
            other = {field["name"]: field["value"] for field in rows[call_id]["fields"]}
            if other.get("block") is None or validate_ref(other["block"], rows, f"objects[{call_id}].block", "Crystal::Block") != index:
                raise ProjectionUnsupported(f"objects[{index}].call.block: not reciprocal")


def enum_value(
    schema: dict[str, Any],
    declared: str,
    preferred: str | None = None,
    declaring_class: str | None = None,
) -> dict[str, Any]:
    enum = enum_for_declared_type(schema, declared.rstrip("?"), declaring_class)
    if enum is None:
        raise ProjectionUnsupported(f"no enum domain for {declared}")
    if enum.get("flags"):
        return {"$enum": enum["name"], "declared_type": declared, "names": [], "value": 0}
    variant = next((item for item in enum["variants"] if item["name"] == preferred), enum["variants"][0])
    return {"$enum": enum["name"], "declared_type": declared, "name": variant["name"], "value": variant["value"]}


def scalar_default(
    schema: dict[str, Any],
    declared: str,
    owner: str,
    field_name: str,
    declaring_class: str | None = None,
) -> Any:
    if declared.endswith("?") or declared == "Nil":
        return None
    if declared == "Bool":
        return False
    if declared == "Int32":
        return 0
    if declared == "String":
        return ""
    if declared == "Char":
        return {"$char": 0}
    if declared.startswith("Array(") and declared.endswith(")"):
        return {"$sequence": declared, "items": []}
    if declared.startswith("Hash(") and declared.endswith(")"):
        return {"$map": declared, "entries": []}
    if enum_for_declared_type(schema, declared, declaring_class):
        return enum_value(schema, declared, declaring_class=declaring_class)
    if declared == "Location":
        return {"$record": "Crystal::Location", "fields": [
            {"name": "filename", "value": None},
            {"name": "line_number", "value": 0},
            {"name": "column_number", "value": 0},
        ]}
    resolved = expected_runtime_type(declared, owner, field_name)
    if resolved.startswith("Crystal::"):
        raise ProjectionUnsupported(f"no non-null synthetic default for {owner}.{field_name}: {declared}")
    raise ProjectionUnsupported(f"no synthetic default for {owner}.{field_name}: {declared}")


def make_row(schema: dict[str, Any], effective: dict[str, list[dict[str, Any]]], index: int, type_name: str, overrides: dict[str, Any] | None = None) -> dict[str, Any]:
    overrides = overrides or {}
    fields = []
    for field in effective[type_name]:
        name = field["name"]
        value = overrides[name] if name in overrides else scalar_default(
            schema,
            field["declared_type"],
            type_name,
            name,
            field.get("declared_by"),
        )
        fields.append({"name": name, "value": value})
    return {"id": index, "identity_kind": "ast", "type": type_name, "fields": fields}


def reference(index: int, type_name: str, kind: str = "ast") -> dict[str, Any]:
    return {"$ref": index, "kind": kind, "type": type_name}


def test_source_and_schema(schema: dict[str, Any], raw_schema: bytes, effective: dict[str, list[dict[str, Any]]]) -> None:
    map_hash = sha256(raw_schema)
    values_text = VALUES_CR.read_text()
    found = re.search(r'SCHEMA_MAP_SHA256 = "([0-9a-f]{64})"', values_text)
    check(found is not None and found.group(1) == map_hash, "schema hash differs from compiled constant")
    check(schema["research_map_sha256"] == "f5aa022796c6e374b675b1b6498989e575b57a822424920b7b8f36d7858bc8a1", "source map lineage hash changed")

    pin_root = ROOT / schema["pin"]["source_root"]
    actual_bindings = 0
    for binding in schema["source_bindings"]:
        path = (pin_root if binding["root"] == "pin" else ROOT) / binding["path"]
        data = path.read_bytes()
        check(len(data) == binding["bytes"], f"source byte length drift: {binding['root']}:{binding['path']}")
        check(sha256(data) == binding["sha256"], f"source hash drift: {binding['root']}:{binding['path']}")
        actual_bindings += 1
    check(actual_bindings == 26, "unexpected source binding count")

    classes = schema["classes"]
    check(len(classes) == 99, "class declaration count changed")
    check(sum(item["abstract"] for item in classes) == 4, "abstract class count changed")
    check(sum(not item["abstract"] for item in classes) == 95, "concrete class count changed")
    check(sum(len(item["direct_fields"]) for item in classes) == 288, "direct getter declaration count changed")
    check(sum(len(fields) for fields in effective.values()) == 829, "derived effective getter count changed")
    check(sum(len(effective["Crystal::" + item["name"]]) for item in classes if not item["abstract"]) == 801, "concrete effective getter count changed")

    ast_path = pin_root / "src/compiler/crystal/syntax/ast.cr"
    lines = ast_path.read_text().splitlines()
    declaration_re = re.compile(r"^\s*(abstract\s+)?class\s+([A-Za-z_][A-Za-z_0-9]*)(?:\s*<\s*([A-Za-z_:][A-Za-z_0-9:]*))?")
    for item in classes:
        source = item["source"]
        check(source["path"] == "src/compiler/crystal/syntax/ast.cr", f"unexpected class source {item['name']}")
        line = lines[source["line"] - 1]
        match = declaration_re.search(line)
        check(match is not None, f"class source anchor missing at {source['line']} for {item['name']}")
        check(match.group(2) == item["name"].split("::")[-1], f"class declaration/name mismatch for {item['name']}")
        check(bool(match.group(1)) == item["abstract"], f"class abstract flag mismatch for {item['name']}")
        parent = match.group(3)
        check(parent == item["parent"], f"class parent mismatch for {item['name']}: {parent} != {item['parent']}")
        for field in item["direct_fields"]:
            field_source = field["source"]
            text = (pin_root / field_source["path"]).read_text().splitlines()
            check(0 < field_source["line"] <= len(text), f"getter source line out of range: {item['name']}.{field['name']}")
            check(bool(text[field_source["line"] - 1].strip()), f"empty getter source line: {item['name']}.{field['name']}")

    syntax = (pin_root / schema["syntax_glob"]["entry"]["path"]).read_text()
    glob_path = pin_root / "src/compiler/crystal/syntax"
    actual_glob = sorted("src/compiler/crystal/syntax/" + path.name for path in glob_path.glob("*.cr"))
    expected_glob = [item["path"] for item in schema["syntax_glob"]["members"]]
    check(actual_glob == expected_glob, "syntax require glob membership/order drift")
    check('require "./syntax/*"' in syntax, "syntax require glob expression absent")

    schema_text = SCHEMA_CR.read_text()
    branch_starts = list(re.finditer(r"^    if node\.class == Crystal::([A-Za-z_][A-Za-z_0-9]*)$", schema_text, re.M))
    check(len(branch_starts) == 95, "runtime dispatch does not have exactly 95 concrete class branches")
    generated: dict[str, list[tuple[str, str, str]]] = {}
    field_re = re.compile(r'^      fields << field\("([^"]+)", encode_value\(typed\.([A-Za-z_][A-Za-z_0-9]*\??), context, ".*", "([^"]+)"\)\)$')
    for match in branch_starts:
        name = "Crystal::" + match.group(1)
        body_start = match.end()
        return_match = re.search(r'^      return \{"' + re.escape(name) + r'", fields\}$', schema_text[body_start:], re.M)
        check(return_match is not None, f"dispatch branch missing terminal row: {name}")
        body = schema_text[body_start:body_start + return_match.start()]
        fields = []
        for line in body.splitlines():
            parsed = field_re.match(line)
            if parsed:
                fields.append((parsed.group(1), parsed.group(2), parsed.group(3)))
        expected = [(field["name"], field["getter"], field["declared_type"]) for field in effective[name]]
        check(fields == expected, f"generated getter dispatch differs from compact schema for {name}")
        generated[name] = fields
    check(set(generated) == {"Crystal::" + item["name"] for item in classes if not item["abstract"]}, "runtime class roster differs from schema")

    all_fields = {field["name"] for fields in effective.values() for field in fields}
    check("name_size" in {field["name"] for field in effective["Crystal::Call"]}, "Call.name_size missing")
    check("name_end_location" not in all_fields, "derived Call.name_end_location must remain excluded")
    check(any(item["method"] == "Crystal::Call#name_end_location" for item in schema["derived_method_exclusions"]), "Call.name_end_location exclusion is not named")

    values = VALUES_CR.read_text()
    check("value.each do |key, item|" in values, "Hash encoding does not follow actual each order")
    check("keys.sort" not in values and "entries.sort" not in values, "Hash encoding sorts raw entry order")
    check("def self.encode_value(value : Char" in values and "value.ord" in values, "Char exact codepoint encoder is missing")
    check("unclassified runtime value" in values, "unknown runtime values do not fail closed")
    graph_text = GRAPH_CR.read_text()
    check("Iterative Kosaraju classification" in graph_text, "cycle validation is not iterative SCC classification")
    check("unclassified identity-reference cycle component" in graph_text, "unclassified graph cycles do not fail closed")
    check("Call.block" in graph_text and "Block.call" in graph_text and "internal_edges.size == 2" in graph_text, "cycle exception is not restricted to the exact reciprocal Call/Block pair")
    check("ignored[" not in graph_text and "visit_cycle_graph" not in graph_text, "cycle validation omits an edge or uses the prior traversal")
    observer = OBSERVER_CR.read_text()
    check("parser.parse" in observer and '"projection_status"' in observer, "parse and projection statuses are not separately recorded")
    check('LibC::O_RDONLY | LibC::O_NOFOLLOW | LibC::O_NONBLOCK | LibC::O_CLOEXEC' in observer, "source open is not bounded against symlink/FIFO inputs")
    check("LibC.read(fd, buffer.to_unsafe + total" in observer and "MAX_SOURCE_BYTES + 1" in observer, "source read is not capped with one-byte overflow detection")
    check("total.to_i64 == expected_bytes && actual_sha256 == expected_sha256" in observer, "actual bounded source bytes are not checked against caller bindings")
    check("File.read" not in observer and "File.info" not in observer and "File.exists?" not in observer, "source or output uses unbounded/check-then-use File APIs")
    check('LibC::O_WRONLY | LibC::O_CREAT | LibC::O_EXCL | LibC::O_NOFOLLOW | LibC::O_CLOEXEC' in observer, "artifact creation is not exclusive and no-follow")
    check('artifact_bytes = artifact.to_json + "\\n"' in observer, "artifact final newline is outside the frozen output buffer")
    check("artifact_bytes.bytesize > PinFullAstProjection::MAX_ARTIFACT_BYTES" in observer, "artifact cap omits the final serialized bytes")
    check("pin_full_ast_write_exclusive(output_path, artifact_bytes)" in observer and "hexdigest(artifact_bytes)" in observer and '"artifact_bytes"    => pin_full_ast_json(artifact_bytes.bytesize.to_i64)' in observer, "artifact write/hash/count do not share the exact final buffer")
    limit_start = observer.index("if artifact_bytes.bytesize > PinFullAstProjection::MAX_ARTIFACT_BYTES")
    limit_end = observer.index("pin_full_ast_write_exclusive(output_path, artifact_bytes)", limit_start)
    limit_terminal = observer[limit_start:limit_end]
    check('"schema"            => pin_full_ast_json("adamas-pin-full-ast-terminal-v1")' in limit_terminal, "artifact-cap terminal uses a distinct terminal schema")
    check('"projection_status" => pin_full_ast_json(projection_status)' in limit_terminal and '"artifact_status"   => pin_full_ast_json("limit_exceeded_not_written")' in limit_terminal, "artifact-cap terminal loses parse/projection or admission status")
    write_start = observer.index("rescue ex : PinFullAstOutputError")
    write_end = observer.index("\n  end", write_start)
    write_terminal = observer[write_start:write_end]
    check('"schema"            => pin_full_ast_json("adamas-pin-full-ast-terminal-v1")' in write_terminal, "exclusive-write failure does not use the terminal schema")
    check('"parse_status"      => pin_full_ast_json(parse_status)' in write_terminal and '"projection_status" => pin_full_ast_json(projection_status)' in write_terminal, "exclusive-write failure loses established parse/projection statuses")
    check('"artifact_status"   => pin_full_ast_json("write_failed_not_admitted")' in write_terminal, "exclusive-write failure can be confused with an admitted artifact")
    check("LibC.fstat(fd, pointerof(before))" in observer and "LibC.fstat(fd, pointerof(after))" in observer and "input_changed" in observer, "source descriptor is not rechecked after the bounded read")
    check("bytes.bytesize > PinFullAstProjection::MAX_ARTIFACT_BYTES" in observer, "exclusive writer can create an over-limit artifact")


def test_wire_discriminators(schema: dict[str, Any], effective: dict[str, list[dict[str, Any]]]) -> None:
    nop = make_row(schema, effective, 0, "Crystal::Nop")
    nop_tree = {"root": reference(0, "Crystal::Nop"), "objects": [nop]}
    validate_wire(nop_tree, schema, effective)
    check(True, "known minimal tree validates")

    def expect_rejected(tree: dict[str, Any], description: str, clue: str | None = None) -> None:
        try:
            validate_wire(tree, schema, effective)
            raise AssertionError(f"{description} was accepted")
        except ProjectionUnsupported as exc:
            check(clue is None or clue in str(exc), f"{description} failed for an unrelated reason: {exc}")
            if clue is None:
                check(True, description + " fails closed")

    def expect_value_rejected(
        owner: str,
        field_name: str,
        declared: str,
        value: Any,
        description: str,
        clue: str,
        declaring_class: str | None = None,
    ) -> None:
        try:
            map_value_type(schema, owner, field_name, declared, value, [], description, declaring_class)
            raise AssertionError(f"{description} was accepted")
        except ProjectionUnsupported as exc:
            check(clue in str(exc), f"{description} failed for an unrelated reason: {exc}")

    unknown_kind = copy.deepcopy(nop_tree)
    unknown_kind["objects"][0]["type"] = "Crystal::UnknownNode"
    try:
        validate_wire(unknown_kind, schema, effective)
        raise AssertionError("unknown kind was accepted")
    except ProjectionUnsupported:
        check(True, "unknown kind fails closed")

    unknown_field = copy.deepcopy(nop_tree)
    unknown_field["objects"][0]["fields"][0]["name"] = "invented"
    try:
        validate_wire(unknown_field, schema, effective)
        raise AssertionError("unknown field was accepted")
    except ProjectionUnsupported:
        check(True, "unknown field fails closed")

    dangling = copy.deepcopy(nop_tree)
    dangling["root"]["$ref"] = 7
    try:
        validate_wire(dangling, schema, effective)
        raise AssertionError("dangling reference was accepted")
    except ProjectionUnsupported:
        check(True, "dangling reference fails closed")

    literal = make_row(schema, effective, 1, "Crystal::NumberLiteral", {
        "value": "1",
        "kind": enum_value(schema, "NumberKind", "I32"),
    })
    expr_type = next(field["declared_type"] for field in effective["Crystal::Expressions"] if field["name"] == "expressions")
    root_expr = make_row(schema, effective, 0, "Crystal::Expressions", {
        "expressions": {"$sequence": expr_type, "items": [reference(1, "Crystal::NumberLiteral")]},
        "keyword": enum_value(schema, "Keyword", "None"),
    })
    tree_a = {"root": reference(0, "Crystal::Expressions"), "objects": [root_expr, literal]}
    validate_wire(tree_a, schema, effective)
    tree_b = copy.deepcopy(tree_a)
    value_field = next(field for field in tree_b["objects"][1]["fields"] if field["name"] == "value")
    value_field["value"] = "2"
    validate_wire(tree_b, schema, effective)
    check(len(tree_a["objects"]) == len(tree_b["objects"]), "nested mutation fixture changed node count")
    check(tree_a != tree_b, "equal-count nested scalar mutation was ignored")

    # Python bool is an int subtype and compares equal to 1. The enum transport
    # must nevertheless require a JSON integer with exact runtime type.
    bool_enum = make_row(schema, effective, 0, "Crystal::NumberLiteral", {
        "value": "1",
        "kind": enum_value(schema, "NumberKind", "I16"),
    })
    bool_enum["fields"][[field["name"] for field in bool_enum["fields"]].index("kind")]["value"]["value"] = True
    expect_rejected({"root": reference(0, "Crystal::NumberLiteral"), "objects": [bool_enum]}, "bool-as-enum numeric value")

    # Generic.suffix declares a lexical nested enum as the unqualified token
    # Suffix. The old root-only lookup cannot resolve the captured
    # Crystal::Generic::Suffix tag; the effective field's declared_by binding
    # supplies the lexical owner without a file or corpus special case.
    suffix_field = next(field for field in effective["Crystal::Generic"] if field["name"] == "suffix")
    suffix_enum = enum_for_declared_type(schema, suffix_field["declared_type"], suffix_field["declared_by"])
    check(suffix_field["declared_type"] == "Suffix" and suffix_field["declared_by"] == "Generic", "Generic.suffix declaration owner changed")
    check(enum_for_type(schema, "Suffix") is None, "unqualified Suffix unexpectedly resolves without its declaring owner")
    check(suffix_enum is not None and suffix_enum["name"] == "Crystal::Generic::Suffix", "Generic.suffix did not resolve to its lexical enum")
    if suffix_enum is None:
        raise AssertionError("Generic.suffix lexical enum is missing")
    for variant in suffix_enum["variants"]:
        suffix_value = {
            "$enum": suffix_enum["name"],
            "declared_type": suffix_field["declared_type"],
            "name": variant["name"],
            "value": variant["value"],
        }
        expect_value_rejected(
            "Crystal::Generic", "suffix", "Suffix", suffix_value,
            f"captured Generic.suffix {variant['name']} without lexical owner", "no encoding contract",
        )
        generic_row = make_row(schema, effective, 0, "Crystal::Generic", {
            "name": reference(1, "Crystal::Nop"),
            "suffix": suffix_value,
        })
        generic_tree = {
            "root": reference(0, "Crystal::Generic"),
            "objects": [generic_row, make_row(schema, effective, 1, "Crystal::Nop")],
        }
        validate_wire(generic_tree, schema, effective)
        check(True, f"Generic.suffix {variant['name']} resolves through its declared lexical owner")

    wrong_owner_suffix = {
        "$enum": suffix_enum["name"], "declared_type": "Suffix", "name": "Question", "value": 1,
    }
    expect_value_rejected(
        "Crystal::Generic", "suffix", "Suffix", wrong_owner_suffix,
        "nested Suffix under the wrong declaring class", "no encoding contract", "NumberLiteral",
    )
    wrong_suffix_tag = copy.deepcopy(wrong_owner_suffix)
    wrong_suffix_tag["$enum"] = "Crystal::NumberKind"
    expect_value_rejected(
        "Crystal::Generic", "suffix", "Suffix", wrong_suffix_tag,
        "wrong lexical enum tag", "malformed Crystal::Generic::Suffix enum", "Generic",
    )
    wrong_suffix_value = copy.deepcopy(wrong_owner_suffix)
    wrong_suffix_value["value"] = 0
    expect_value_rejected(
        "Crystal::Generic", "suffix", "Suffix", wrong_suffix_value,
        "known nested enum name with mismatched numeric value", "unknown enum member/value", "Generic",
    )
    bool_suffix_value = copy.deepcopy(wrong_owner_suffix)
    bool_suffix_value["value"] = True
    expect_value_rejected(
        "Crystal::Generic", "suffix", "Suffix", bool_suffix_value,
        "bool-as-nested-enum numeric value", "unknown enum member/value", "Generic",
    )
    unknown_suffix_value = copy.deepcopy(wrong_owner_suffix)
    unknown_suffix_value.update(name="Invented", value=99)
    expect_value_rejected(
        "Crystal::Generic", "suffix", "Suffix", unknown_suffix_value,
        "unknown nested enum member", "unknown enum member/value", "Generic",
    )

    regex_value_type = next(field["declared_type"] for field in effective["Crystal::RegexLiteral"] if field["name"] == "value")
    regex_options_type = next(field["declared_type"] for field in effective["Crystal::RegexLiteral"] if field["name"] == "options")
    regex_options_enum = enum_for_type(schema, regex_options_type)
    if regex_options_enum is None:
        raise AssertionError("Regex options enum schema is missing")
    flags_raw = 6
    flags_names = [variant["name"] for variant in regex_options_enum["variants"] if flags_raw & variant["value"] == variant["value"]]
    flags_value = {
        "$enum": regex_options_enum["name"],
        "declared_type": regex_options_type,
        "names": flags_names,
        "value": flags_raw,
    }
    regex_tree = {"root": reference(0, "Crystal::RegexLiteral"), "objects": [
        make_row(schema, effective, 0, "Crystal::RegexLiteral", {
            "value": reference(1, "Crystal::Nop"),
            "options": flags_value,
        }),
        make_row(schema, effective, 1, "Crystal::Nop"),
    ]}
    check(regex_value_type == "ASTNode", "RegexLiteral.value source type changed unexpectedly")
    validate_wire(regex_tree, schema, effective)
    check(True, "known Regex flags retain schema declaration order including aliases")
    for mutation_name, mutate in (
        ("unknown flags bit", lambda item: item.update(value=flags_raw | (1 << 63))),
        ("reordered flags aliases", lambda item: item.update(names=list(reversed(flags_names)))),
        ("wrong flags name", lambda item: item.update(names=["UNKNOWN"] + flags_names[1:])),
        ("extra flags name", lambda item: item.update(names=flags_names + ["UNKNOWN"])),
    ):
        mutated = copy.deepcopy(regex_tree)
        option_value = next(field["value"] for field in mutated["objects"][0]["fields"] if field["name"] == "options")
        mutate(option_value)
        expect_rejected(mutated, mutation_name)

    location_record = {"$record": "Crystal::Location", "fields": [
        {"name": "filename", "value": None},
        {"name": "line_number", "value": 1},
        {"name": "column_number", "value": 2},
    ]}
    location_tree = {"root": reference(0, "Crystal::Nop"), "objects": [
        make_row(schema, effective, 0, "Crystal::Nop", {"location": location_record}),
    ]}
    validate_wire(location_tree, schema, effective)
    check(True, "exact inline Location field record validates")
    for mutation_name, mutate in (
        ("extra inline Location field key", lambda item: item.update(extra=None)),
        ("out-of-range inline Location coordinate", lambda item: item.update(value=2**31)),
    ):
        mutated = copy.deepcopy(location_tree)
        location_value = next(field["value"] for field in mutated["objects"][0]["fields"] if field["name"] == "location")
        target = location_value["fields"][0] if "extra" in mutation_name else location_value["fields"][1]
        mutate(target)
        expect_rejected(mutated, mutation_name)

    hash_entry_type = next(field["declared_type"] for field in effective["Crystal::HashLiteral"] if field["name"] == "entries")
    hash_entry = {"$record": "Crystal::HashLiteral::Entry", "fields": [
        {"name": "key", "value": reference(1, "Crystal::Nop")},
        {"name": "value", "value": reference(2, "Crystal::Nop")},
    ]}
    hash_tree = {"root": reference(0, "Crystal::HashLiteral"), "objects": [
        make_row(schema, effective, 0, "Crystal::HashLiteral", {
            "entries": {"$sequence": hash_entry_type, "items": [hash_entry]},
        }),
        make_row(schema, effective, 1, "Crystal::Nop"),
        make_row(schema, effective, 2, "Crystal::Nop"),
    ]}
    validate_wire(hash_tree, schema, effective)
    check(True, "exact HashLiteral Entry field record validates")
    extra_hash_entry = copy.deepcopy(hash_tree)
    hash_entry_wire = next(field["value"]["items"][0] for field in extra_hash_entry["objects"][0]["fields"] if field["name"] == "entries")
    hash_entry_wire["fields"][0]["extra"] = None
    expect_rejected(extra_hash_entry, "extra HashLiteral Entry field key")

    hash_of_type = next(field["declared_type"] for field in effective["Crystal::HashLiteral"] if field["name"] == "of")
    hash_of_entry = {"$record": "Crystal::HashLiteral::Entry", "fields": [
        {"name": "key", "value": reference(1, "Crystal::Nop")},
        {"name": "value", "value": reference(2, "Crystal::Nop")},
    ]}
    hash_of_tree = {"root": reference(0, "Crystal::HashLiteral"), "objects": [
        make_row(schema, effective, 0, "Crystal::HashLiteral", {"of": hash_of_entry}),
        make_row(schema, effective, 1, "Crystal::Nop"),
        make_row(schema, effective, 2, "Crystal::Nop"),
    ]}
    check(hash_of_type == "Entry?", "HashLiteral.of source declaration changed unexpectedly")
    check(expected_runtime_type("Entry", "Crystal::HashLiteral", "of") == "Entry", "Entry resolution rewrote the source declaration token")
    validate_wire(hash_of_tree, schema, effective)
    check(True, "non-null HashLiteral.of Entry value record validates")
    foreign_hash_of = copy.deepcopy(hash_of_tree)
    foreign_record = next(field["value"] for field in foreign_hash_of["objects"][0]["fields"] if field["name"] == "of")
    foreign_record["$record"] = "Crystal::NamedTupleLiteral::Entry"
    expect_rejected(foreign_hash_of, "foreign Entry record under HashLiteral.of", "malformed Crystal::HashLiteral::Entry")
    foreign_fields_hash_of = copy.deepcopy(hash_of_tree)
    foreign_fields_hash_of["objects"][0]["fields"][[f["name"] for f in foreign_fields_hash_of["objects"][0]["fields"]].index("of")]["value"]["fields"][0]["value"] = "not-an-AST-node"
    expect_rejected(foreign_fields_hash_of, "non-reference key in HashLiteral.of Entry", "malformed typed reference")
    expect_value_rejected(
        "Crystal::ArrayLiteral", "elements", "Entry", hash_of_entry,
        "Entry value in unrelated ArrayLiteral.elements context", "unclassified Entry context",
    )

    tuple_entry_type = next(field["declared_type"] for field in effective["Crystal::NamedTupleLiteral"] if field["name"] == "entries")
    tuple_entry = {"$record": "Crystal::NamedTupleLiteral::Entry", "fields": [
        {"name": "key", "value": "key"},
        {"name": "value", "value": reference(1, "Crystal::Nop")},
    ]}
    tuple_tree = {"root": reference(0, "Crystal::NamedTupleLiteral"), "objects": [
        make_row(schema, effective, 0, "Crystal::NamedTupleLiteral", {
            "entries": {"$sequence": tuple_entry_type, "items": [tuple_entry]},
        }),
        make_row(schema, effective, 1, "Crystal::Nop"),
    ]}
    validate_wire(tuple_tree, schema, effective)
    check(True, "exact NamedTupleLiteral Entry field record validates")
    extra_tuple_entry = copy.deepcopy(tuple_tree)
    tuple_entry_wire = next(field["value"]["items"][0] for field in extra_tuple_entry["objects"][0]["fields"] if field["name"] == "entries")
    tuple_entry_wire["fields"][1]["extra"] = None
    expect_rejected(extra_tuple_entry, "extra NamedTupleLiteral Entry field key")

    self_ref = make_row(schema, effective, 0, "Crystal::Expressions")
    self_ref_field = next(field for field in effective["Crystal::Expressions"] if field["name"] == "expressions")
    self_ref["fields"][[f["name"] for f in self_ref["fields"]].index("expressions")]["value"] = {
        "$sequence": self_ref_field["declared_type"],
        "items": [reference(0, "Crystal::Expressions")],
    }
    try:
        validate_wire({"root": reference(0, "Crystal::Expressions"), "objects": [self_ref]}, schema, effective)
        raise AssertionError("valid-shape Expressions self-cycle was accepted")
    except ProjectionUnsupported as exc:
        check("cycle" in str(exc), "self-cycle failed for an unrelated wire-shape reason")

    # Both reciprocal references remain in the graph. This one exact pair is
    # the only source-backed cyclic SCC that may be serialized.
    call = make_row(schema, effective, 0, "Crystal::Call", {"block": reference(1, "Crystal::Block")})
    block = make_row(schema, effective, 1, "Crystal::Block", {
        "body": reference(2, "Crystal::Nop"),
        "call": reference(0, "Crystal::Call"),
    })
    body = make_row(schema, effective, 2, "Crystal::Nop")
    pair_tree = {"root": reference(0, "Crystal::Call"), "objects": [call, block, body]}
    validate_wire(pair_tree, schema, effective)
    check(True, "source-backed reciprocal Call/Block cycle is accepted")

    owned_body_cycle = make_row(schema, effective, 0, "Crystal::Call", {"block": reference(1, "Crystal::Block")})
    body_expressions_type = next(field["declared_type"] for field in effective["Crystal::Block"] if field["name"] == "body")
    expression_items_type = next(field["declared_type"] for field in effective["Crystal::Expressions"] if field["name"] == "expressions")
    body_calls_owner = make_row(schema, effective, 1, "Crystal::Block", {
        "body": reference(2, "Crystal::Expressions"),
        "call": reference(0, "Crystal::Call"),
    })
    body_expression = make_row(schema, effective, 2, "Crystal::Expressions", {
        "expressions": {"$sequence": expression_items_type, "items": [reference(0, "Crystal::Call")]},
    })
    check(body_expressions_type == "ASTNode", "Block.body source type changed unexpectedly")
    try:
        validate_wire({"root": reference(0, "Crystal::Call"), "objects": [owned_body_cycle, body_calls_owner, body_expression]}, schema, effective)
        raise AssertionError("Block.body -> Expressions -> owning Call cycle was accepted")
    except ProjectionUnsupported as exc:
        check("cycle" in str(exc) and "4 internal edge occurrences" in str(exc), "long Block.body cycle failed for an unrelated wire-shape reason")

    # An extra Call.args path makes the same Call/Block identities an
    # inadmissible SCC. The result must not depend on field traversal order.
    call_args_type = next(field["declared_type"] for field in effective["Crystal::Call"] if field["name"] == "args")
    call_with_parallel_path = make_row(schema, effective, 0, "Crystal::Call", {
        "args": {"$sequence": call_args_type, "items": [reference(1, "Crystal::Block")]},
        "block": reference(1, "Crystal::Block"),
    })
    block_with_backlink = make_row(schema, effective, 1, "Crystal::Block", {
        "body": reference(2, "Crystal::Nop"),
        "call": reference(0, "Crystal::Call"),
    })
    parallel_path_rows = [call_with_parallel_path, block_with_backlink, make_row(schema, effective, 2, "Crystal::Nop")]
    parallel_path_tree = {"root": reference(0, "Crystal::Call"), "objects": parallel_path_rows}
    try:
        validate_wire(parallel_path_tree, schema, effective)
        raise AssertionError("Call.args parallel path through the reciprocal Call/Block pair was accepted")
    except ProjectionUnsupported as exc:
        check("cycle" in str(exc) and "3 internal edge occurrences" in str(exc), "Call.args parallel path failed for an unrelated wire-shape reason")
    for reverse_fields in (False, True):
        reordered_rows = copy.deepcopy(parallel_path_rows)
        if reverse_fields:
            for row in reordered_rows:
                row["fields"].reverse()
        try:
            validate_cycles(reordered_rows)
            raise AssertionError(f"Call.args extra SCC edge passed when reverse_fields={reverse_fields}")
        except ProjectionUnsupported as exc:
            check("3 internal edge occurrences" in str(exc), f"SCC result changed with field order {reverse_fields}")

    inner_block = make_row(schema, effective, 1, "Crystal::Block", {"body": reference(4, "Crystal::Nop"), "call": reference(2, "Crystal::Call")})
    inner_call = make_row(schema, effective, 2, "Crystal::Call", {"block": reference(1, "Crystal::Block")})
    outer_block = make_row(schema, effective, 3, "Crystal::Block", {"body": reference(2, "Crystal::Call"), "call": reference(0, "Crystal::Call")})
    outer_call = make_row(schema, effective, 0, "Crystal::Call", {"block": reference(3, "Crystal::Block")})
    nested_pairs = [outer_call, inner_block, inner_call, outer_block, make_row(schema, effective, 4, "Crystal::Nop")]
    validate_wire({"root": reference(0, "Crystal::Call"), "objects": nested_pairs}, schema, effective)
    check(True, "two legal nested reciprocal Call/Block SCCs with an acyclic cross-edge are accepted")

    chain_length = 1_500
    expression_type = next(field["declared_type"] for field in effective["Crystal::Expressions"] if field["name"] == "expressions")
    deep_rows = []
    for index in range(chain_length):
        child_type = "Crystal::Expressions" if index + 1 < chain_length else "Crystal::Nop"
        child_ref = reference(index + 1, child_type)
        deep_rows.append(make_row(schema, effective, index, "Crystal::Expressions", {
            "expressions": {"$sequence": expression_type, "items": [child_ref]},
        }))
    deep_rows.append(make_row(schema, effective, chain_length, "Crystal::Nop"))
    validate_wire({"root": reference(0, "Crystal::Expressions"), "objects": deep_rows}, schema, effective)
    check(len(deep_rows) > 1_000, "deep iterative cycle fixture is not deeper than the recursive safety threshold")
    check(True, "deep acyclic AST reference chain is accepted without recursive graph traversal")

    unpack_declared_type = next(field["declared_type"] for field in effective["Crystal::Block"] if field["name"] == "unpacks")
    unpack_block = make_row(schema, effective, 0, "Crystal::Block", {
        "body": reference(1, "Crystal::Nop"),
        "unpacks": {
            "$map": unpack_declared_type,
            "entries": [
                {"key": 2, "value": reference(2, "Crystal::Expressions")},
                {"key": 1, "value": reference(3, "Crystal::Expressions")},
            ],
        },
    })
    map_tree = {"root": reference(0, "Crystal::Block"), "objects": [
        unpack_block,
        make_row(schema, effective, 1, "Crystal::Nop"),
        make_row(schema, effective, 2, "Crystal::Expressions"),
        make_row(schema, effective, 3, "Crystal::Expressions"),
    ]}
    validate_wire(map_tree, schema, effective)
    keys = [entry["key"] for entry in next(f["value"] for f in unpack_block["fields"] if f["name"] == "unpacks")["entries"]]
    check(keys == [2, 1], "two-entry unpack map order was not retained")
    reversed_tree = copy.deepcopy(map_tree)
    reversed_map = next(f["value"] for f in reversed_tree["objects"][0]["fields"] if f["name"] == "unpacks")
    reversed_map["entries"].reverse()
    validate_wire(reversed_tree, schema, effective)
    check(map_tree != reversed_tree, "reversing raw map entry order was normalized away")

    broken_backlink = copy.deepcopy(pair_tree)
    broken_block = next(field for field in broken_backlink["objects"][1]["fields"] if field["name"] == "call")
    broken_block["value"] = None
    try:
        validate_wire(broken_backlink, schema, effective)
        raise AssertionError("nonreciprocal Block.call was accepted")
    except ProjectionUnsupported as exc:
        check("reciprocal" in str(exc), "backlink failed for an unrelated reason")


def main() -> int:
    global SCHEMA
    SCHEMA, raw_schema = read_schema()
    effective = effective_fields(SCHEMA)
    test_source_and_schema(SCHEMA, raw_schema, effective)
    test_wire_discriminators(SCHEMA, effective)
    print(f"{PASS_COUNT} PASS; source/runtime coverage remains unverified; no Crystal child invoked")
    return 0


if __name__ == "__main__":
    SCHEMA: dict[str, Any]
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"FAIL after {PASS_COUNT} checks: {error}", file=sys.stderr)
        raise
