#!/usr/bin/env python3
"""Offline validator and comparator for saved Pin/candidate JSONL records."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import sys

MANIFEST_SCHEMA = "common-control-ast-diff/v2"
RECORD_SCHEMA = "common-control-ast-record/v3"
RESULT_SCHEMA = "common-control-ast-diff-result/v2"
PROJECTION_SCHEMA = "common-control-ast-normalized/v13"
INDEX_CALL_NAMES = {"[]", "[]?"}
INDEX_FORM_NAMES = {"index_read": "[]", "index_read_safe": "[]?"}
HEX_SHA256 = re.compile(r"\A[0-9a-f]{64}\Z")
HEX_GIT_COMMIT = re.compile(r"\A[0-9a-f]{40}\Z")
CANONICAL_I32 = re.compile(r"\A(?:0|[1-9][0-9]*)\Z")
BLOCK_PARAMETER_KEYWORDS = frozenset({
    "abstract", "alias", "alignof", "annotation", "as", "as?", "asm",
    "begin", "break", "case", "class", "def", "do", "else", "elsif",
    "end", "ensure", "enum", "extend", "false", "for", "fun", "if",
    "in", "include", "instance_alignof", "instance_sizeof", "is_a?", "lib",
    "macro", "module", "next", "nil", "nil?", "of", "offsetof", "out",
    "pointerof", "private", "protected", "require", "rescue", "responds_to?",
    "return", "select", "self", "sizeof", "struct", "super", "then", "true",
    "type", "typeof", "uninitialized", "union", "unless", "until", "verbatim",
    "when", "while", "with", "yield",
})
DEFINITION_PARAMETER_KEYWORDS = frozenset({
    "annotation", "as", "as?", "do", "else", "elsif", "ensure", "for", "is_a?", "nil?",
    "of", "rescue", "responds_to?", "super", "then", "type", "uninitialized", "union", "verbatim", "when",
})


class ContractError(ValueError):
    """Input or saved probe output violates the closed contract."""


def _exact_keys(value, expected, where):
    if type(value) is not dict:
        raise ContractError(f"{where} must be an object")
    actual = set(value)
    expected = set(expected)
    if actual != expected:
        missing = sorted(expected - actual)
        extra = sorted(actual - expected)
        raise ContractError(f"{where} keys differ (missing={missing}, extra={extra})")


def _string(value, where, *, nonempty=True):
    if type(value) is not str or (nonempty and not value):
        raise ContractError(f"{where} must be {'a nonempty ' if nonempty else 'a '}string")
    return value


def _digest(value, where):
    if type(value) is not str or not HEX_SHA256.fullmatch(value):
        raise ContractError(f"{where} must be a lowercase SHA-256 digest")
    return value


def _relative_path(value, where):
    text = _string(value, where)
    posix = PurePosixPath(text)
    raw_parts = text.split("/")
    if posix.is_absolute() or not posix.parts or any(part in ("", ".", "..") for part in raw_parts):
        raise ContractError(f"{where} must be a clean relative POSIX path")
    if "\\" in text or "\x00" in text:
        raise ContractError(f"{where} contains a forbidden path character")
    return posix


def validate_manifest(manifest):
    _exact_keys(
        manifest,
        {
            "schema", "status", "purpose", "projection_schema", "comparison_root",
            "pin_authority", "candidate_preparation_anchor", "fixtures",
            "proposed_repository_paths", "reused_repository_paths",
        },
        "manifest",
    )
    if manifest["schema"] != MANIFEST_SCHEMA:
        raise ContractError("unsupported manifest schema")
    if manifest["status"] != "FROZEN_FIXTURE_CORPUS":
        raise ContractError("manifest must identify a frozen fixture corpus")
    _string(manifest["purpose"], "manifest.purpose")
    if manifest["projection_schema"] != PROJECTION_SCHEMA:
        raise ContractError("unsupported projection schema")

    _exact_keys(manifest["comparison_root"], {"pin_strategy", "candidate_strategy", "wrapper_tag"}, "comparison_root")
    if manifest["comparison_root"] != {
        "pin_strategy": "parser_return_value",
        "candidate_strategy": "syntax_tree_root",
        "wrapper_tag": "root",
    }:
        raise ContractError("comparison root must use the actual whole parser roots")

    pin = manifest["pin_authority"]
    _exact_keys(pin, {"crystal_version", "crystal_sha256", "parser_source_sha256", "lexer_source_sha256", "ast_source_sha256"}, "pin_authority")
    _string(pin["crystal_version"], "pin_authority.crystal_version")
    for key in ("crystal_sha256", "parser_source_sha256", "lexer_source_sha256", "ast_source_sha256"):
        _digest(pin[key], f"pin_authority.{key}")

    anchor = manifest["candidate_preparation_anchor"]
    _exact_keys(anchor, {"git_head", "source_sha256", "refresh_before_execution"}, "candidate_preparation_anchor")
    if type(anchor["git_head"]) is not str or not HEX_GIT_COMMIT.fullmatch(anchor["git_head"]):
        raise ContractError("candidate_preparation_anchor.git_head must be a full lowercase Git commit ID")
    if type(anchor["refresh_before_execution"]) is not bool or not anchor["refresh_before_execution"]:
        raise ContractError("candidate source hashes must be explicitly marked for refresh")
    sources = anchor["source_sha256"]
    if type(sources) is not dict or not sources:
        raise ContractError("candidate_preparation_anchor.source_sha256 must be nonempty")
    for path, digest in sources.items():
        _relative_path(path, "candidate source path")
        _digest(digest, f"candidate source hash for {path}")

    fixtures = manifest["fixtures"]
    if type(fixtures) is not list or not fixtures:
        raise ContractError("manifest fixture roster must be a nonempty list")
    ids = []
    paths = set()
    allowed_pin_statuses = {"ast", "syntax_error"}
    for index, fixture in enumerate(fixtures):
        where = f"fixtures[{index}]"
        _exact_keys(fixture, {"id", "path", "bytes", "sha256", "expected_pin_parser_status", "source_repo_path", "comparison_role"}, where)
        fixture_id = _string(fixture["id"], f"{where}.id")
        ids.append(fixture_id)
        relative = _relative_path(fixture["path"], f"{where}.path")
        path_text = relative.as_posix()
        if path_text in paths:
            raise ContractError(f"duplicate fixture path: {path_text}")
        paths.add(path_text)
        if type(fixture["bytes"]) is not int or fixture["bytes"] < 0:
            raise ContractError(f"{where}.bytes must be a nonnegative integer")
        _digest(fixture["sha256"], f"{where}.sha256")
        if type(fixture["expected_pin_parser_status"]) is not str or fixture["expected_pin_parser_status"] not in allowed_pin_statuses:
            raise ContractError(f"{where}.expected_pin_parser_status is unsupported")
        _relative_path(fixture["source_repo_path"], f"{where}.source_repo_path")
        if type(fixture["comparison_role"]) is not str or fixture["comparison_role"] not in {"common_control", "admitted_match_candidate", "coverage_gap"}:
            raise ContractError(f"{where}.comparison_role is unsupported")
    if len(set(ids)) != len(ids):
        raise ContractError("fixture IDs must be unique")

    for key in ("proposed_repository_paths", "reused_repository_paths"):
        rows = manifest[key]
        if type(rows) is not list:
            raise ContractError(f"manifest.{key} must be a list")
        for index, path in enumerate(rows):
            _relative_path(path, f"manifest.{key}[{index}]")
        if len(set(rows)) != len(rows):
            raise ContractError(f"manifest.{key} must not contain duplicate paths")
    return fixtures


def authenticate_fixtures(manifest, fixture_root):
    rows = validate_manifest(manifest)
    root = Path(fixture_root).resolve(strict=True)
    if not root.is_dir():
        raise ContractError("fixture root is not a directory")
    authenticated = {}
    for row in rows:
        relative = _relative_path(row["path"], f"fixture {row['id']} path")
        path = root.joinpath(*relative.parts)
        current = root
        for part in relative.parts:
            current = current / part
            if current.is_symlink():
                raise ContractError(f"fixture path contains a symlink: {row['path']}")
        try:
            resolved = path.resolve(strict=True)
            resolved.relative_to(root)
        except (FileNotFoundError, ValueError) as error:
            raise ContractError(f"fixture path is missing or escapes its root: {row['path']}") from error
        if not resolved.is_file():
            raise ContractError(f"fixture is not a regular file: {row['path']}")
        raw = resolved.read_bytes()
        digest = hashlib.sha256(raw).hexdigest()
        if len(raw) != row["bytes"] or digest != row["sha256"]:
            raise ContractError(f"fixture authentication failed: {row['path']}")
        authenticated[row["id"]] = digest
    return authenticated


def _validate_range(value, where, source_bytes):
    _exact_keys(value, {"tag", "start_byte", "end_byte"}, where)
    if value["tag"] != "range":
        raise ContractError(f"{where}.tag must be 'range'")
    start, end = value["start_byte"], value["end_byte"]
    if type(start) is not int or type(end) is not int or start < 0 or end < start or end > source_bytes:
        raise ContractError(f"{where} has invalid byte bounds")


def _simple_block_parameter_name(name):
    if type(name) is not str or not name or name == "_" or name in BLOCK_PARAMETER_KEYWORDS:
        return False
    if name.endswith(("?", "!")):
        return False

    def identifier_start(character):
        codepoint = ord(character)
        return 0x61 <= codepoint <= 0x7A or codepoint == 0x5F or codepoint > 0x9F

    def identifier_part(character):
        codepoint = ord(character)
        return (
            0x41 <= codepoint <= 0x5A
            or 0x61 <= codepoint <= 0x7A
            or codepoint == 0x5F
            or 0x30 <= codepoint <= 0x39
            or codepoint > 0x9F
        )

    return identifier_start(name[0]) and all(identifier_part(character) for character in name[1:])


def _simple_definition_parameter_name(name):
    return type(name) is str and (name in DEFINITION_PARAMETER_KEYWORDS or _simple_block_parameter_name(name))


def _simple_instance_variable_name(name):
    if type(name) is not str or not name.startswith("@") or len(name) < 2:
        return False
    identifier = name[1:]

    def identifier_start(character):
        codepoint = ord(character)
        return 0x61 <= codepoint <= 0x7A or codepoint == 0x5F or codepoint > 0x9F

    def identifier_part(character):
        codepoint = ord(character)
        return (
            0x41 <= codepoint <= 0x5A
            or 0x61 <= codepoint <= 0x7A
            or codepoint == 0x5F
            or 0x30 <= codepoint <= 0x39
            or codepoint > 0x9F
        )

    return identifier_start(identifier[0]) and all(identifier_part(character) for character in identifier[1:])


def _ordinary_receiver_method_name(name):
    if type(name) is not str or not name:
        return False
    spelling = name[:-1] if name.endswith(("?", "!")) else name
    if not spelling:
        return False

    def identifier_start(character):
        codepoint = ord(character)
        return 0x41 <= codepoint <= 0x5A or 0x61 <= codepoint <= 0x7A or codepoint == 0x5F or codepoint > 0x9F

    def identifier_part(character):
        codepoint = ord(character)
        return (
            0x41 <= codepoint <= 0x5A
            or 0x61 <= codepoint <= 0x7A
            or codepoint == 0x5F
            or 0x30 <= codepoint <= 0x39
            or codepoint > 0x9F
        )

    return identifier_start(spelling[0]) and all(identifier_part(character) for character in spelling[1:])


def _simple_class_variable_name(name):
    return type(name) is str and name.startswith("@@") and _simple_instance_variable_name(name[1:])


def _validate_call_block(value, where, depth):
    _exact_keys(value, {"tag", "parameters", "body"}, where)
    if value["tag"] != "block":
        raise ContractError(f"{where}.tag must be 'block'")
    parameters = value["parameters"]
    if type(parameters) is not list:
        raise ContractError(f"{where}.parameters must be an ordered list")
    seen = set()
    for index, parameter in enumerate(parameters):
        parameter_where = f"{where}.parameters[{index}]"
        _string(parameter, parameter_where)
        if not _simple_block_parameter_name(parameter):
            raise ContractError(f"{parameter_where} is outside the simple block-parameter subset")
        if parameter in seen:
            raise ContractError(f"{parameter_where} duplicates an earlier block parameter")
        seen.add(parameter)
    validate_normalized(value["body"], f"{where}.body", depth + 1)


def validate_normalized(node, where="$", depth=0, position="value"):
    if depth > 512:
        raise ContractError(f"{where} exceeds normalized depth limit")
    if type(node) is not dict:
        raise ContractError(f"{where} must be a normalized node object")
    tag = node.get("tag")
    if type(tag) is not str:
        raise ContractError(f"{where}.tag must be a string")
    if position == "outer_root":
        if tag != "root":
            raise ContractError(f"{where} must have the outer root wrapper")
    elif position == "when_arm":
        if tag != "when":
            raise ContractError(f"{where} must be a direct case.whens member")
    elif position == "op_assign_target":
        if tag not in {"var", "instance_var", "class_var", "call"}:
            raise ContractError(f"{where} is outside the OpAssign target subset")
    elif position == "value":
        if tag in {"root", "when", "class_var"}:
            raise ContractError(f"{where} has reserved tag {tag!r} outside its allowed position")
    else:
        raise ContractError(f"{where} has an unknown normalized position")

    def child(field):
        validate_normalized(node[field], f"{where}.{field}", depth + 1)
    if tag == "root":
        _exact_keys(node, {"tag", "kind", "value"}, where)
        kind = _string(node["kind"], f"{where}.kind")
        if kind not in {"nop", "number", "bool", "var", "instance_var", "string", "interpolated", "seq", "group", "call", "pointer_of", "if", "unless", "case", "range_literal", "array_literal", "and", "or", "assign", "op_assign", "multi_assign", "prefix_loop", "control_transfer", "exception_handler", "class_def", "function_def", "method_def"}:
            raise ContractError(f"{where}.kind is outside the projection")
        child("value")
        if node["value"]["tag"] != kind:
            raise ContractError(f"{where}.kind does not describe the actual root value")
    elif tag == "nop":
        _exact_keys(node, {"tag"}, where)
    elif tag == "number":
        _exact_keys(node, {"tag", "text", "kind"}, where)
        text = _string(node["text"], f"{where}.text")
        if node["kind"] != "i32" or not CANONICAL_I32.fullmatch(text) or len(text) > 10 or (len(text) == 10 and text > "2147483647"):
            raise ContractError(f"{where} is outside canonical unsuffixed decimal i32")
    elif tag == "bool":
        _exact_keys(node, {"tag", "value"}, where)
        if type(node["value"]) is not bool:
            raise ContractError(f"{where}.value must be boolean")
    elif tag == "var":
        _exact_keys(node, {"tag", "name"}, where)
        _string(node["name"], f"{where}.name")
    elif tag == "instance_var":
        _exact_keys(node, {"tag", "name"}, where)
        name = _string(node["name"], f"{where}.name")
        if not _simple_instance_variable_name(name):
            raise ContractError(f"{where}.name is outside the simple instance-variable subset")
    elif tag == "class_var":
        if position != "op_assign_target":
            raise ContractError(f"{where} has reserved tag 'class_var' outside its allowed position")
        _exact_keys(node, {"tag", "name"}, where)
        name = _string(node["name"], f"{where}.name")
        if not _simple_class_variable_name(name):
            raise ContractError(f"{where}.name is outside the simple class-variable subset")
    elif tag == "string":
        _exact_keys(node, {"tag", "value"}, where)
        _string(node["value"], f"{where}.value", nonempty=False)
    elif tag == "interpolated":
        _exact_keys(node, {"tag", "pieces"}, where)
        pieces = node["pieces"]
        if type(pieces) is not list or not pieces:
            raise ContractError(f"{where}.pieces must be a nonempty ordered list")
        has_expression = False
        previous_was_text = False
        for index, piece in enumerate(pieces):
            validate_normalized(piece, f"{where}.pieces[{index}]", depth + 1)
            if piece["tag"] == "string":
                if previous_was_text:
                    raise ContractError(f"{where}.pieces must coalesce adjacent string text")
                if not piece["value"]:
                    raise ContractError(f"{where}.pieces must omit empty string text")
                previous_was_text = True
            else:
                previous_was_text = False
                has_expression = True
        if not has_expression:
            raise ContractError(f"{where} with only text must normalize as a string")
    elif tag == "seq":
        _exact_keys(node, {"tag", "items"}, where)
        if type(node["items"]) is not list:
            raise ContractError(f"{where}.items must be a list")
        for index, item in enumerate(node["items"]):
            validate_normalized(item, f"{where}.items[{index}]", depth + 1)
    elif tag == "group":
        _exact_keys(node, {"tag", "value"}, where)
        child("value")
    elif tag == "pointer_of":
        _exact_keys(node, {"tag", "expression"}, where)
        child("expression")
    elif tag == "range_literal":
        _exact_keys(node, {"tag", "exclusive", "left", "right"}, where)
        if type(node["exclusive"]) is not bool:
            raise ContractError(f"{where}.exclusive must be boolean")
        child("left")
        child("right")
    elif tag == "array_literal":
        _exact_keys(node, {"tag", "elements", "element_type"}, where)
        elements = node["elements"]
        element_type = node["element_type"]
        if type(elements) is not list:
            raise ContractError(f"{where}.elements must be an ordered list")
        if not elements and element_type is None:
            raise ContractError(f"{where} cannot represent an untyped empty array")
        for index, element in enumerate(elements):
            validate_normalized(element, f"{where}.elements[{index}]", depth + 1)
            if element["tag"] == "type_path":
                raise ContractError(f"{where}.elements[{index}] must be an expression value")
        if element_type is not None:
            validate_normalized(element_type, f"{where}.element_type", depth + 1)
            if element_type["tag"] != "type_path":
                raise ContractError(f"{where}.element_type must be null or a type path")
    elif tag == "prefix_loop":
        _exact_keys(node, {"tag", "polarity", "condition", "body"}, where)
        polarity = _string(node["polarity"], f"{where}.polarity")
        if polarity not in {"while", "until"}:
            raise ContractError(f"{where}.polarity must retain while/until identity")
        child("condition")
        child("body")
    elif tag == "control_transfer":
        _exact_keys(node, {"tag", "kind", "value"}, where)
        kind = _string(node["kind"], f"{where}.kind")
        if kind not in {"return", "break", "next"}:
            raise ContractError(f"{where}.kind must retain return/break/next identity")
        if node["value"] is not None:
            child("value")
    elif tag in {"and", "or"}:
        _exact_keys(node, {"tag", "left", "right"}, where)
        child("left")
        child("right")
    elif tag == "call":
        _exact_keys(node, {"tag", "form", "name", "receiver", "args", "block"}, where)
        form = _string(node["form"], f"{where}.form")
        if form not in {
            "implicit", "implicit_arguments", "parenthesized_direct", "receiver",
            "receiver_parenthesized", "receiver_command_arguments", *INDEX_FORM_NAMES,
        }:
            raise ContractError(f"{where}.form is outside the selected-call subset")
        name = _string(node["name"], f"{where}.name")
        args = node["args"]
        if type(args) is not list:
            raise ContractError(f"{where}.args must be a list")
        receiver = node["receiver"]
        block = node["block"]
        if block is not None:
            _validate_call_block(block, f"{where}.block", depth)
            if form in INDEX_FORM_NAMES:
                raise ContractError(f"{where} index reads cannot carry a block in this projection")
        if form == "implicit":
            if name in INDEX_CALL_NAMES or receiver is not None or args:
                raise ContractError(f"{where} implicit call must have no receiver or arguments")
        elif form == "implicit_arguments":
            if name in INDEX_CALL_NAMES or receiver is not None or not args:
                raise ContractError(f"{where} implicit-arguments call requires ordered arguments and no receiver")
        elif form == "parenthesized_direct":
            if name in INDEX_CALL_NAMES or receiver is not None:
                raise ContractError(f"{where} direct call must not have a receiver")
        elif form == "receiver":
            if name in INDEX_CALL_NAMES or receiver is None or args:
                raise ContractError(f"{where} receiver call must have a receiver and no arguments")
            validate_normalized(receiver, f"{where}.receiver", depth + 1)
        elif form == "receiver_parenthesized":
            if name in INDEX_CALL_NAMES or receiver is None:
                raise ContractError(f"{where} parenthesized receiver call must have a nonreserved name and receiver")
            validate_normalized(receiver, f"{where}.receiver", depth + 1)
        elif form == "receiver_command_arguments":
            if name in INDEX_CALL_NAMES or receiver is None or not args or not _ordinary_receiver_method_name(name):
                raise ContractError(
                    f"{where} receiver command call requires an ordinary method name, receiver, and arguments"
                )
            validate_normalized(receiver, f"{where}.receiver", depth + 1)
        else:
            if name != INDEX_FORM_NAMES[form] or receiver is None:
                raise ContractError(f"{where} index read form and reserved name do not match or receiver is absent")
            validate_normalized(receiver, f"{where}.receiver", depth + 1)
        for index, argument in enumerate(args):
            validate_normalized(argument, f"{where}.args[{index}]", depth + 1)
    elif tag in {"if", "unless"}:
        expected = {"tag", "condition", "then", "else"}
        if tag == "if":
            expected.add("ternary")
        _exact_keys(node, expected, where)
        if tag == "if" and type(node["ternary"]) is not bool:
            raise ContractError(f"{where}.ternary must be boolean")
        for field in ("condition", "then", "else"):
            child(field)
    elif tag == "case":
        _exact_keys(node, {"tag", "subject", "whens", "else"}, where)
        child("subject")
        if type(node["whens"]) is not list or not node["whens"]:
            raise ContractError(f"{where}.whens must be a nonempty ordered list")
        for index, arm in enumerate(node["whens"]):
            validate_normalized(arm, f"{where}.whens[{index}]", depth + 1, position="when_arm")
        child("else")
    elif tag == "when":
        _exact_keys(node, {"tag", "conditions", "body"}, where)
        if type(node["conditions"]) is not list or not node["conditions"]:
            raise ContractError(f"{where}.conditions must be a nonempty ordered list")
        for index, condition in enumerate(node["conditions"]):
            validate_normalized(condition, f"{where}.conditions[{index}]", depth + 1)
        child("body")
    elif tag == "assign":
        _exact_keys(node, {"tag", "target", "value"}, where)
        child("target")
        child("value")
    elif tag == "op_assign":
        _exact_keys(node, {"tag", "target", "op", "value"}, where)
        operator = _string(node["op"], f"{where}.op")
        if operator not in {"+", "-", "*"}:
            raise ContractError(f"{where}.op is outside the selected +, -, * operator stems")
        target = node["target"]
        validate_normalized(target, f"{where}.target", depth + 1, position="op_assign_target")
        if target["tag"] not in {"var", "instance_var", "class_var", "call"}:
            raise ContractError(f"{where}.target is outside the selected OpAssign target subset")
        if target["tag"] == "call" and target["form"] != "index_read":
            raise ContractError(f"{where}.target must use ordinary index_read")
        child("value")
    elif tag == "multi_assign":
        _exact_keys(node, {"tag", "targets", "values"}, where)
        targets = node["targets"]
        values = node["values"]
        if type(targets) is not list or len(targets) < 2:
            raise ContractError(f"{where}.targets must contain at least two Var or InstanceVar targets")
        if type(values) is not list or not values or len(values) not in (1, len(targets)):
            raise ContractError(f"{where}.values must contain one or the target count")
        for index, target in enumerate(targets):
            validate_normalized(target, f"{where}.targets[{index}]", depth + 1)
            if target["tag"] not in {"var", "instance_var"}:
                raise ContractError(f"{where}.targets[{index}] must be a Var or InstanceVar target")
        for index, value in enumerate(values):
            validate_normalized(value, f"{where}.values[{index}]", depth + 1)
    elif tag == "type_path":
        _exact_keys(node, {"tag", "absolute", "segments"}, where)
        if type(node["absolute"]) is not bool:
            raise ContractError(f"{where}.absolute must be boolean")
        segments = node["segments"]
        if type(segments) is not list or not segments:
            raise ContractError(f"{where}.segments must be a nonempty ordered list")
        for index, segment in enumerate(segments):
            _string(segment, f"{where}.segments[{index}]")
    elif tag == "class_def":
        _exact_keys(node, {"tag", "name", "body"}, where)
        child("name")
        child("body")
        if node["name"]["tag"] != "type_path" or node["body"]["tag"] != "class_body":
            raise ContractError(f"{where} must retain a type-path name and class-body wrapper")
    elif tag == "class_body":
        _exact_keys(node, {"tag", "members"}, where)
        members = node["members"]
        if type(members) is not list or not members:
            raise ContractError(f"{where}.members must be a nonempty ordered list")
        for index, member in enumerate(members):
            validate_normalized(member, f"{where}.members[{index}]", depth + 1)
            if member["tag"] != "method_def":
                raise ContractError(f"{where}.members[{index}] is outside the projected method subset")
    elif tag == "method_def":
        required = {"tag", "name", "signature", "body"}
        _exact_keys(node, required | ({"visibility"} if "visibility" in node else set()), where)
        _string(node["name"], f"{where}.name")
        if "visibility" in node:
            visibility = _string(node["visibility"], f"{where}.visibility")
            if visibility not in {"private", "protected"}:
                raise ContractError(f"{where}.visibility is outside the projected modifier subset")
        child("signature")
        child("body")
        if node["signature"]["tag"] != "method_signature" or node["body"]["tag"] != "method_body":
            raise ContractError(f"{where} must retain method signature and body wrappers")
    elif tag == "method_signature":
        _exact_keys(node, {"tag", "parameters", "return_type"}, where)
        if type(node["parameters"]) is not list:
            raise ContractError(f"{where}.parameters must be an ordered list")
        for index, parameter in enumerate(node["parameters"]):
            validate_normalized(parameter, f"{where}.parameters[{index}]", depth + 1)
            if parameter["tag"] != "parameter":
                raise ContractError(f"{where}.parameters[{index}] must retain a parameter node")
        if node["return_type"] is not None:
            child("return_type")
            if node["return_type"]["tag"] != "type_path":
                raise ContractError(f"{where}.return_type must be null or a type path")
    elif tag == "method_body":
        _exact_keys(node, {"tag", "value"}, where)
        child("value")
    elif tag == "function_def":
        _exact_keys(node, {"tag", "name", "signature", "body"}, where)
        _string(node["name"], f"{where}.name")
        child("signature")
        child("body")
        if node["signature"]["tag"] != "function_signature" or node["body"]["tag"] != "function_body":
            raise ContractError(f"{where} must retain function signature and body wrappers")
    elif tag == "function_signature":
        _exact_keys(node, {"tag", "parameters", "return_type"}, where)
        if type(node["parameters"]) is not list:
            raise ContractError(f"{where}.parameters must be an ordered list")
        for index, parameter in enumerate(node["parameters"]):
            validate_normalized(parameter, f"{where}.parameters[{index}]", depth + 1)
            if parameter["tag"] != "parameter" or parameter["type"] is None:
                raise ContractError(f"{where}.parameters[{index}] must retain a typed parameter")
        child("return_type")
        if node["return_type"]["tag"] != "type_path":
            raise ContractError(f"{where}.return_type must retain a type path")
    elif tag == "parameter":
        _exact_keys(node, {"tag", "name", "type"}, where)
        if not _simple_definition_parameter_name(node["name"]):
            raise ContractError(f"{where}.name is outside the simple parameter subset")
        if node["type"] is not None:
            child("type")
            if node["type"]["tag"] != "type_path":
                raise ContractError(f"{where}.type must be null or a type path")
    elif tag == "function_body":
        _exact_keys(node, {"tag", "value"}, where)
        child("value")
    elif tag == "exception_handler":
        _exact_keys(node, {"tag", "form", "protected", "rescues", "else", "ensure"}, where)
        form = _string(node["form"], f"{where}.form")
        if form not in {"explicit", "implicit"}:
            raise ContractError(f"{where}.form must be explicit or implicit")
        child("protected")
        rescues = node["rescues"]
        if type(rescues) is not list:
            raise ContractError(f"{where}.rescues must be an ordered list")
        saw_catchall = False
        for index, arm in enumerate(rescues):
            validate_normalized(arm, f"{where}.rescues[{index}]", depth + 1)
            if arm["tag"] != "rescue_arm":
                raise ContractError(f"{where}.rescues[{index}] must be a rescue-arm wrapper")
            if saw_catchall:
                raise ContractError(f"{where}.rescues has an arm after a catch-all")
            if arm["types"] is None:
                saw_catchall = True
        else_arm = node["else"]
        ensure_arm = node["ensure"]
        if else_arm is not None:
            validate_normalized(else_arm, f"{where}.else", depth + 1)
            if else_arm["tag"] != "exception_else" or not rescues:
                raise ContractError(f"{where}.else requires rescue arms and an exception-else wrapper")
        if ensure_arm is not None:
            validate_normalized(ensure_arm, f"{where}.ensure", depth + 1)
            if ensure_arm["tag"] != "exception_ensure":
                raise ContractError(f"{where}.ensure must use an exception-ensure wrapper")
        if not rescues and ensure_arm is None:
            raise ContractError(f"{where} must retain at least one rescue or ensure clause")
    elif tag == "rescue_arm":
        _exact_keys(node, {"tag", "types", "binder", "body"}, where)
        types = node["types"]
        if types is not None:
            if type(types) is not list or not types:
                raise ContractError(f"{where}.types must be null or a nonempty ordered list")
            for index, type_path in enumerate(types):
                validate_normalized(type_path, f"{where}.types[{index}]", depth + 1)
                if type_path["tag"] != "type_path":
                    raise ContractError(f"{where}.types[{index}] must be a type path")
        if node["binder"] is not None:
            _string(node["binder"], f"{where}.binder")
        child("body")
    elif tag in {"exception_else", "exception_ensure"}:
        _exact_keys(node, {"tag", "body"}, where)
        child("body")
    else:
        raise ContractError(f"{where}.tag is unknown: {tag!r}")


def _strict_json_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ContractError(f"duplicate JSON object key: {key}")
        result[key] = value
    return result


def load_jsonl(path, side):
    records = []
    seen = set()
    try:
        text = Path(path).read_text(encoding="utf-8")
    except OSError as error:
        raise ContractError(f"cannot read {side} records: {error}") from error
    if not text:
        raise ContractError(f"{side} record stream is empty")
    for line_number, line in enumerate(text.splitlines(), 1):
        if not line.strip():
            raise ContractError(f"{side} has a blank JSONL row at line {line_number}")
        try:
            row = json.loads(line, object_pairs_hook=_strict_json_object)
        except (json.JSONDecodeError, ContractError) as error:
            raise ContractError(f"{side} has invalid JSON on line {line_number}: {error}") from error
        if type(row) is not dict:
            raise ContractError(f"{side} line {line_number} must be an object")
        fixture_id = row.get("fixture")
        if type(fixture_id) is not str or not fixture_id:
            raise ContractError(f"{side} line {line_number} has no nonempty fixture ID")
        if fixture_id in seen:
            raise ContractError(f"{side} has duplicate fixture ID {fixture_id!r}")
        seen.add(fixture_id)
        records.append(row)
    return records


def _validate_issue(issue, where, source_bytes):
    _exact_keys(issue, {"tag", "code", "message", "range"}, where)
    if issue["tag"] != "issue":
        raise ContractError(f"{where}.tag must be 'issue'")
    _string(issue["code"], f"{where}.code")
    _string(issue["message"], f"{where}.message")
    _validate_range(issue["range"], f"{where}.range", source_bytes)


def validate_record(row, side, expected_digest, source_bytes):
    base = {"schema", "fixture", "parser_status", "source_sha256"}
    _string(row.get("schema"), f"{side}.schema")
    if row["schema"] != RECORD_SCHEMA:
        raise ContractError(f"{side} has unsupported record schema")
    fixture_id = _string(row.get("fixture"), f"{side}.fixture")
    status = _string(row.get("parser_status"), f"{side}.parser_status")
    digest = _digest(row.get("source_sha256"), f"{side}.source_sha256")
    if digest != expected_digest:
        raise ContractError(f"{side} source hash does not match authenticated fixture {fixture_id}")

    if side == "Pin":
        if status == "ast":
            projection = row.get("projection_status")
            if projection == "mapped":
                _exact_keys(row, base | {"projection_status", "normalized"}, f"Pin record {fixture_id}")
                validate_normalized(row["normalized"], f"Pin[{fixture_id}].normalized", position="outer_root")
            elif projection == "incomparable":
                _exact_keys(row, base | {"projection_status", "projection_error"}, f"Pin record {fixture_id}")
                _string(row["projection_error"], f"Pin[{fixture_id}].projection_error")
            else:
                raise ContractError(f"Pin[{fixture_id}] has unknown or missing projection status")
        elif status == "syntax_error":
            _exact_keys(row, base | {"message", "line", "column"}, f"Pin record {fixture_id}")
            _string(row["message"], f"Pin[{fixture_id}].message")
            if type(row["line"]) is not int or row["line"] < 1 or type(row["column"]) is not int or row["column"] < 1:
                raise ContractError(f"Pin[{fixture_id}] has invalid syntax-error location")
        else:
            raise ContractError(f"Pin[{fixture_id}] has unsupported parser status {status!r}")
    else:
        if status == "complete":
            projection = row.get("projection_status")
            if projection == "mapped":
                _exact_keys(row, base | {"projection_status", "normalized"}, f"candidate record {fixture_id}")
                validate_normalized(row["normalized"], f"candidate[{fixture_id}].normalized", position="outer_root")
            elif projection == "incomparable":
                _exact_keys(row, base | {"projection_status", "projection_error"}, f"candidate record {fixture_id}")
                _string(row["projection_error"], f"candidate[{fixture_id}].projection_error")
            else:
                raise ContractError(f"candidate[{fixture_id}] has unknown or missing projection status")
        elif status in {"unsupported", "rejected", "budgetexceeded"}:
            _exact_keys(row, base | {"issue"}, f"candidate record {fixture_id}")
            _validate_issue(row["issue"], f"candidate[{fixture_id}].issue", source_bytes)
        else:
            raise ContractError(f"candidate[{fixture_id}] has unknown parser status {status!r}")
    return fixture_id


def validate_record_sets(manifest, authenticated, pin_rows, candidate_rows):
    expected_ids = [row["id"] for row in manifest["fixtures"]]
    fixture_lengths = {row["id"]: row["bytes"] for row in manifest["fixtures"]}
    if not expected_ids:
        raise ContractError("empty fixture roster cannot be compared")
    for label, rows in (("Pin", pin_rows), ("candidate", candidate_rows)):
        ids = [row.get("fixture") for row in rows]
        if ids != expected_ids:
            raise ContractError(f"{label} row count/order does not exactly match the nonempty manifest roster")
        for fixture_id, row in zip(expected_ids, rows):
            validate_record(row, label, authenticated[fixture_id], fixture_lengths[fixture_id])
            if label == "Pin":
                expected_status = next(item["expected_pin_parser_status"] for item in manifest["fixtures"] if item["id"] == fixture_id)
                if row["parser_status"] != expected_status:
                    raise ContractError(f"Pin status for {fixture_id} differs from the measured manifest expectation")
    return expected_ids


def first_difference(left, right, path="$" ):
    if type(left) is not type(right):
        return {"path": path, "pin": left, "candidate": right}
    if isinstance(left, dict):
        keys = sorted(set(left) | set(right))
        for key in keys:
            if key not in left or key not in right:
                return {"path": f"{path}.{key}", "pin": left.get(key, "<missing>"), "candidate": right.get(key, "<missing>")}
            diff = first_difference(left[key], right[key], f"{path}.{key}")
            if diff is not None:
                return diff
        return None
    if isinstance(left, list):
        if len(left) != len(right):
            return {"path": f"{path}.length", "pin": len(left), "candidate": len(right)}
        for index, (a, b) in enumerate(zip(left, right)):
            diff = first_difference(a, b, f"{path}[{index}]")
            if diff is not None:
                return diff
        return None
    return None if left == right else {"path": path, "pin": left, "candidate": right}


def classify(pin, candidate):
    pin_status = pin["parser_status"]
    candidate_status = candidate["parser_status"]
    if pin_status == "syntax_error":
        if candidate_status == "complete":
            return {"outcome": "candidate_accepts_pin_syntax_error"}
        return {"outcome": "both_refused_distinctly", "candidate_status": candidate_status}

    if pin["projection_status"] != "mapped":
        return {"outcome": "incomparable", "detail": pin["projection_error"]}
    if candidate_status == "unsupported":
        return {"outcome": "unsupported_gap", "issue": candidate["issue"]}
    if candidate_status == "rejected":
        return {"outcome": "rejection_disagreement", "issue": candidate["issue"]}
    if candidate_status == "budgetexceeded":
        return {"outcome": "candidate_budget_exceeded", "issue": candidate["issue"]}
    if candidate["projection_status"] != "mapped":
        return {"outcome": "incomparable", "detail": candidate["projection_error"]}
    diff = first_difference(pin["normalized"], candidate["normalized"])
    return {"outcome": "match" if diff is None else "ast_shape_mismatch", "difference": diff}


def compare_records(manifest, fixture_root, pin_rows, candidate_rows):
    authenticated = authenticate_fixtures(manifest, fixture_root)
    expected_ids = validate_record_sets(manifest, authenticated, pin_rows, candidate_rows)
    pin_by_id = {row["fixture"]: row for row in pin_rows}
    candidate_by_id = {row["fixture"]: row for row in candidate_rows}
    results = []
    for fixture_id in expected_ids:
        results.append({"fixture": fixture_id, **classify(pin_by_id[fixture_id], candidate_by_id[fixture_id])})
    summary = {}
    for row in results:
        summary[row["outcome"]] = summary.get(row["outcome"], 0) + 1
    return {"schema": RESULT_SCHEMA, "summary": summary, "results": results}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    packet_root = Path(__file__).resolve().parent
    parser.add_argument("--manifest", type=Path, default=packet_root / "fixture-manifest.json")
    parser.add_argument("--fixture-root", type=Path, default=packet_root)
    parser.add_argument("--pin-records", type=Path, required=True, help="saved JSONL from the separately run Pin adapter")
    parser.add_argument("--candidate-records", type=Path, required=True, help="saved JSONL from the separately run candidate adapter")
    args = parser.parse_args(argv)
    try:
        manifest = json.loads(args.manifest.read_text(encoding="utf-8"), object_pairs_hook=_strict_json_object)
        validate_manifest(manifest)
        pin_rows = load_jsonl(args.pin_records, "Pin")
        candidate_rows = load_jsonl(args.candidate_records, "candidate")
        result = compare_records(manifest, args.fixture_root, pin_rows, candidate_rows)
        print(json.dumps(result, sort_keys=True, separators=(",", ":")))
        return 0 if all(row["outcome"] == "match" for row in result["results"]) else 1
    except (OSError, json.JSONDecodeError, ContractError) as error:
        print(json.dumps({"schema": RESULT_SCHEMA, "infrastructure_error": str(error)}, sort_keys=True, separators=(",", ":")), file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
