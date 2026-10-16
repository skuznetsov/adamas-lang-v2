#!/usr/bin/env python3
"""Freeze and compare the complete local v2 production require closure.

The first baseline records parser classifications and bounded node-kind
inventories. It deliberately does not claim AST parity.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
from typing import Any


PIN = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
EXPECTED_MEMBERS = 50
EXPECTED_LOCAL_EDGES = 54
EXPECTED_EXTERNAL_EDGES = 7
EXPECTED_EXTERNAL_NAMES = 5
CASE_WHEN_EXPECTED_MEMBERS = 52
CASE_WHEN_EXPECTED_LOCAL_EDGES = 56
CASE_WHEN_EXPECTED_EXTERNAL_EDGES = 7
CASE_WHEN_EXPECTED_EXTERNAL_NAMES = 5
PROPERTY_NOMINAL_EXPECTED_MEMBERS = 54
PROPERTY_NOMINAL_EXPECTED_LOCAL_EDGES = 58
PROPERTY_NOMINAL_EXPECTED_EXTERNAL_EDGES = 7
PROPERTY_NOMINAL_EXPECTED_EXTERNAL_NAMES = 5
NOMINAL_CONSTANT_EXPECTED_MEMBERS = 56
NOMINAL_CONSTANT_EXPECTED_LOCAL_EDGES = 60
NOMINAL_CONSTANT_EXPECTED_EXTERNAL_EDGES = 7
NOMINAL_CONSTANT_EXPECTED_EXTERNAL_NAMES = 5
UNION_TYPE_EXPECTED_MEMBERS = 57
UNION_TYPE_EXPECTED_LOCAL_EDGES = 61
UNION_TYPE_EXPECTED_EXTERNAL_EDGES = 7
UNION_TYPE_EXPECTED_EXTERNAL_NAMES = 5
POSTFIX_INDEX_READ_EXPECTED_MEMBERS = 58
POSTFIX_INDEX_READ_EXPECTED_LOCAL_EDGES = 62
POSTFIX_INDEX_READ_EXPECTED_EXTERNAL_EDGES = 7
POSTFIX_INDEX_READ_EXPECTED_EXTERNAL_NAMES = 5
VISIBILITY_RECEIVER_METHOD_EXPECTED_MEMBERS = 58
VISIBILITY_RECEIVER_METHOD_EXPECTED_LOCAL_EDGES = 62
VISIBILITY_RECEIVER_METHOD_EXPECTED_EXTERNAL_EDGES = 7
VISIBILITY_RECEIVER_METHOD_EXPECTED_EXTERNAL_NAMES = 5
VISIBILITY_RECEIVER_CLASS_VARIABLE_EXPECTED_MEMBERS = 59
VISIBILITY_RECEIVER_CLASS_VARIABLE_EXPECTED_LOCAL_EDGES = 63
VISIBILITY_RECEIVER_CLASS_VARIABLE_EXPECTED_EXTERNAL_EDGES = 7
VISIBILITY_RECEIVER_CLASS_VARIABLE_EXPECTED_EXTERNAL_NAMES = 5
RECEIVER_SHORTHAND_SOURCE_EXPECTED_MEMBERS = 61
RECEIVER_SHORTHAND_SOURCE_EXPECTED_LOCAL_EDGES = 65
RECEIVER_SHORTHAND_SOURCE_EXPECTED_EXTERNAL_EDGES = 7
RECEIVER_SHORTHAND_SOURCE_EXPECTED_EXTERNAL_NAMES = 5
TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_EXPECTED_MEMBERS = 62
TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_EXPECTED_LOCAL_EDGES = 66
TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_EXPECTED_EXTERNAL_EDGES = 7
TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_EXPECTED_EXTERNAL_NAMES = 5
OWNER_STATIC_METHOD_EXPECTED_MEMBERS = 68
OWNER_STATIC_METHOD_EXPECTED_LOCAL_EDGES = 72
OWNER_STATIC_METHOD_EXPECTED_EXTERNAL_EDGES = 10
OWNER_STATIC_METHOD_EXPECTED_EXTERNAL_NAMES = 5
COMPILE_SESSION_SOURCE_EXPECTED_MEMBERS = 79
COMPILE_SESSION_SOURCE_EXPECTED_LOCAL_EDGES = 83
COMPILE_SESSION_SOURCE_EXPECTED_EXTERNAL_EDGES = 11
COMPILE_SESSION_SOURCE_EXPECTED_EXTERNAL_NAMES = 5
PROJECT_NOMINAL_SOURCE_EXPECTED_MEMBERS = 85
PROJECT_NOMINAL_SOURCE_EXPECTED_LOCAL_EDGES = 89
PROJECT_NOMINAL_SOURCE_EXPECTED_EXTERNAL_EDGES = 11
PROJECT_NOMINAL_SOURCE_EXPECTED_EXTERNAL_NAMES = 5
MAX_MEMBERS = 50
MAX_SOURCE_BYTES = 64 * 1024
MAX_CLOSURE_BYTES = 512 * 1024
NOMINAL_CONSTANT_MAX_CLOSURE_BYTES = 614_400
UNION_TYPE_MAX_CLOSURE_BYTES = 655_360
POSTFIX_INDEX_READ_MAX_CLOSURE_BYTES = 692_224
VISIBILITY_RECEIVER_METHOD_MAX_CLOSURE_BYTES = 692_224
VISIBILITY_RECEIVER_CLASS_VARIABLE_MAX_CLOSURE_BYTES = 692_224
RECEIVER_SHORTHAND_SOURCE_MAX_CLOSURE_BYTES = 692_224
TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_MAX_CLOSURE_BYTES = 692_224
OWNER_STATIC_METHOD_MAX_CLOSURE_BYTES = 786_432
COMPILE_SESSION_SOURCE_MAX_CLOSURE_BYTES = 851_968
PROJECT_NOMINAL_SOURCE_MAX_CLOSURE_BYTES = 917_504
MAX_CAPTURE_BYTES = 1024 * 1024
ADAPTER_TIMEOUT_SECONDS = 120
SAMPLE_LIMIT = 32
DEFAULT_PROFILE = "source-closure-v1"
CASE_WHEN_PROFILE = "case-when-v1"
PROPERTY_NOMINAL_PROFILE = "property-nominal-54-source-v1"
NOMINAL_CONSTANT_PROFILE = "nominal-constant-56-source-v1"
UNION_TYPE_PROFILE = "union-type-57-source-v1"
POSTFIX_INDEX_READ_PROFILE = "postfix-index-read-source-v1"
VISIBILITY_RECEIVER_METHOD_PROFILE = "visibility-receiver-method-source-v1"
VISIBILITY_RECEIVER_CLASS_VARIABLE_PROFILE = "visibility-receiver-class-variable-source-v1"
RECEIVER_SHORTHAND_SOURCE_PROFILE = "receiver-shorthand-source-v1"
TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_PROFILE = "top-level-path-receiver-call-source-v1"
OWNER_STATIC_METHOD_SOURCE_PROFILE = "owner-static-method-source-v1"
COMPILE_SESSION_SOURCE_PROFILE = "compile-session-source-v1"
PROJECT_NOMINAL_SOURCE_PROFILE = "project-nominal-source-v1"
SOURCE_CLOSURE_PROFILES = {
    DEFAULT_PROFILE: {
        "schema": 1,
        "members": EXPECTED_MEMBERS,
        "local_edges": EXPECTED_LOCAL_EDGES,
        "external_edges": EXPECTED_EXTERNAL_EDGES,
        "external_names": EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": MAX_CLOSURE_BYTES,
        "ready": True,
    },
    # Case/When has a separately reviewed schema and exact require graph. It
    # must be requested explicitly; the legacy schema-1 default stays pinned to
    # its original 50-member inventory and byte cap.
    CASE_WHEN_PROFILE: {
        "schema": 2,
        "members": CASE_WHEN_EXPECTED_MEMBERS,
        "local_edges": CASE_WHEN_EXPECTED_LOCAL_EDGES,
        "external_edges": CASE_WHEN_EXPECTED_EXTERNAL_EDGES,
        "external_names": CASE_WHEN_EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": 557_056,
        "ready": True,
    },
    # Property changes the bounded parser source envelope while retaining the
    # schema-2 closure layout. The historical schema-1 profile and Case profile
    # retain their independent member and byte contracts.
    PROPERTY_NOMINAL_PROFILE: {
        "schema": 2,
        "members": PROPERTY_NOMINAL_EXPECTED_MEMBERS,
        "local_edges": PROPERTY_NOMINAL_EXPECTED_LOCAL_EDGES,
        "external_edges": PROPERTY_NOMINAL_EXPECTED_EXTERNAL_EDGES,
        "external_names": PROPERTY_NOMINAL_EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": 589_824,
        "ready": True,
    },
    # Nominal constant syntax widens the measured production source envelope.
    # Keep its exact reviewed require graph and output area isolated from the
    # historical 50/52/54-member profiles.
    NOMINAL_CONSTANT_PROFILE: {
        "schema": 2,
        "members": NOMINAL_CONSTANT_EXPECTED_MEMBERS,
        "local_edges": NOMINAL_CONSTANT_EXPECTED_LOCAL_EDGES,
        "external_edges": NOMINAL_CONSTANT_EXPECTED_EXTERNAL_EDGES,
        "external_names": NOMINAL_CONSTANT_EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": NOMINAL_CONSTANT_MAX_CLOSURE_BYTES,
        "ready": True,
    },
    # Union type syntax adds one measured owner validator to the current
    # production closure. Keep this profile opt-in and isolated from the
    # historical source-envelope contracts.
    UNION_TYPE_PROFILE: {
        "schema": 2,
        "members": UNION_TYPE_EXPECTED_MEMBERS,
        "local_edges": UNION_TYPE_EXPECTED_LOCAL_EDGES,
        "external_edges": UNION_TYPE_EXPECTED_EXTERNAL_EDGES,
        "external_names": UNION_TYPE_EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": UNION_TYPE_MAX_CLOSURE_BYTES,
        "ready": True,
    },
    # Postfix index-read uses its own source-stable graph and isolated output
    # root; all historical profiles and their denominators remain unchanged.
    POSTFIX_INDEX_READ_PROFILE: {
        "schema": 2,
        "members": POSTFIX_INDEX_READ_EXPECTED_MEMBERS,
        "local_edges": POSTFIX_INDEX_READ_EXPECTED_LOCAL_EDGES,
        "external_edges": POSTFIX_INDEX_READ_EXPECTED_EXTERNAL_EDGES,
        "external_names": POSTFIX_INDEX_READ_EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": POSTFIX_INDEX_READ_MAX_CLOSURE_BYTES,
        "ready": True,
    },
    # Visibility-wrapped receiver methods reuse the existing source closure;
    # this opt-in profile keeps its output lineage isolated without changing
    # any historical member or byte contract.
    VISIBILITY_RECEIVER_METHOD_PROFILE: {
        "schema": 2,
        "members": VISIBILITY_RECEIVER_METHOD_EXPECTED_MEMBERS,
        "local_edges": VISIBILITY_RECEIVER_METHOD_EXPECTED_LOCAL_EDGES,
        "external_edges": VISIBILITY_RECEIVER_METHOD_EXPECTED_EXTERNAL_EDGES,
        "external_names": VISIBILITY_RECEIVER_METHOD_EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": VISIBILITY_RECEIVER_METHOD_MAX_CLOSURE_BYTES,
        "ready": True,
    },
    # The class-variable owner corridor adds one authenticated production
    # helper. Keep this 59-member status-only source profile separate from the
    # historical 58-member visibility-method profile and its output lineage.
    VISIBILITY_RECEIVER_CLASS_VARIABLE_PROFILE: {
        "schema": 2,
        "members": VISIBILITY_RECEIVER_CLASS_VARIABLE_EXPECTED_MEMBERS,
        "local_edges": VISIBILITY_RECEIVER_CLASS_VARIABLE_EXPECTED_LOCAL_EDGES,
        "external_edges": VISIBILITY_RECEIVER_CLASS_VARIABLE_EXPECTED_EXTERNAL_EDGES,
        "external_names": VISIBILITY_RECEIVER_CLASS_VARIABLE_EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": VISIBILITY_RECEIVER_CLASS_VARIABLE_MAX_CLOSURE_BYTES,
        "ready": True,
    },
    # Receiver-shorthand adds two production modules. Keep its exact 61-member
    # graph and output lineage separate; the historical 59-member classvar
    # profile remains immutable.
    RECEIVER_SHORTHAND_SOURCE_PROFILE: {
        "schema": 2,
        "members": RECEIVER_SHORTHAND_SOURCE_EXPECTED_MEMBERS,
        "local_edges": RECEIVER_SHORTHAND_SOURCE_EXPECTED_LOCAL_EDGES,
        "external_edges": RECEIVER_SHORTHAND_SOURCE_EXPECTED_EXTERNAL_EDGES,
        "external_names": RECEIVER_SHORTHAND_SOURCE_EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": RECEIVER_SHORTHAND_SOURCE_MAX_CLOSURE_BYTES,
        "ready": True,
    },
    # Top-level owner calls add one measured parser module to the current
    # receiver-shorthand graph. Keep the exact 62-member source profile and its
    # output lineage separate from every earlier denominator.
    TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_PROFILE: {
        "schema": 2,
        "members": TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_EXPECTED_MEMBERS,
        "local_edges": TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_EXPECTED_LOCAL_EDGES,
        "external_edges": TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_EXPECTED_EXTERNAL_EDGES,
        "external_names": TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_MAX_CLOSURE_BYTES,
        "ready": True,
    },
    # The committed owner-static-method slice adds six native/compiler
    # modules. Keep its exact 68-member graph and output lineage separate from
    # the prior 62-member source-call profile and all earlier denominators.
    OWNER_STATIC_METHOD_SOURCE_PROFILE: {
        "schema": 2,
        "members": OWNER_STATIC_METHOD_EXPECTED_MEMBERS,
        "local_edges": OWNER_STATIC_METHOD_EXPECTED_LOCAL_EDGES,
        "external_edges": OWNER_STATIC_METHOD_EXPECTED_EXTERNAL_EDGES,
        "external_names": OWNER_STATIC_METHOD_EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": OWNER_STATIC_METHOD_MAX_CLOSURE_BYTES,
        "ready": True,
    },
    # CompileSession adds the measured compiler source-provider/discovery
    # modules and the committed parser slices they require. Keep this exact
    # 79-member graph and output lineage isolated from historical profiles.
    COMPILE_SESSION_SOURCE_PROFILE: {
        "schema": 2,
        "members": COMPILE_SESSION_SOURCE_EXPECTED_MEMBERS,
        "local_edges": COMPILE_SESSION_SOURCE_EXPECTED_LOCAL_EDGES,
        "external_edges": COMPILE_SESSION_SOURCE_EXPECTED_EXTERNAL_EDGES,
        "external_names": COMPILE_SESSION_SOURCE_EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": COMPILE_SESSION_SOURCE_MAX_CLOSURE_BYTES,
        "ready": True,
    },
    # Project Nominal adds its six source modules to the measured CompileSession
    # closure. It is admitted for manifest construction and schema-2 adapter
    # validation only; the legacy candidate/Pin baseline runner is not enabled.
    PROJECT_NOMINAL_SOURCE_PROFILE: {
        "schema": 2,
        "members": PROJECT_NOMINAL_SOURCE_EXPECTED_MEMBERS,
        "local_edges": PROJECT_NOMINAL_SOURCE_EXPECTED_LOCAL_EDGES,
        "external_edges": PROJECT_NOMINAL_SOURCE_EXPECTED_EXTERNAL_EDGES,
        "external_names": PROJECT_NOMINAL_SOURCE_EXPECTED_EXTERNAL_NAMES,
        "max_closure_bytes": PROJECT_NOMINAL_SOURCE_MAX_CLOSURE_BYTES,
        "ready": True,
    },
}
PARSE_ISSUE_CODES = {
    "InvalidEncoding",
    "LexicalError",
    "LeadingZeroInteger",
    "UnexpectedToken",
    "ExpectedExpression",
    "ExpectedRightParen",
    "SelfInitialization",
    "InvalidAssignmentTarget",
    "UnsupportedSyntax",
    "IntegerOutOfRange",
    "NestingLimit",
    "NodeLimit",
    "AstDepthLimit",
}
LEX_ERROR_CODES = {
    "BareCarriageReturn",
    "LeadingZeroInteger",
    "MalformedDecimalUInt64",
    "DecimalUInt64OutOfRange",
    "MalformedClassVariable",
    "UnterminatedString",
    "MalformedInteger",
    "InvalidIntegerSuffix",
    "IntegerOutOfRange",
}
EXTERNAL_REQUIRES = {"digest/sha256", "file_utils", "json", "set", "sync/mutex"}
BASELINE_INPUT_PATHS = (
    "tools/candidate/compare_source_closure.py",
    "tools/candidate/source_closure_candidate.cr",
    "tools/oracle/source_closure_pin.cr",
    "tools/candidate/compare_native_slice.py",
    "scripts/prepare_oracle.py",
    "tools/oracle/oracle-manifest.json",
    "spec/frontend/check_source_closure_harness.py",
    "spec/frontend/nil_predicate_spec.cr",
    "spec/frontend/class_variable_call_block_spec.cr",
    "spec/frontend/class_variable_call_block_ownership_spec.cr",
    "spec/frontend/check_class_variable_call_block_projection.py",
    "tools/candidate/source_span_block_projection.py",
    "tools/candidate/source_span_pin_normalizer.py",
    "tools/candidate/compare_parser_slice.py",
)
BASELINE_INPUT_GLOBS = (
    "spec/frontend/fixtures/parser_nil_predicate_*.json",
    "spec/frontend/fixtures/parser_class_variable_call_block_*.json",
)
PERCENT_LITERAL_START = re.compile(r"%(?:[qQwWrRiIxXsS])?[^\w\s%=;:,\.]", re.ASCII)
ROOT_PRELUDE = (
    re.compile(r"^module AdamasV2\s*$"),
    re.compile(r'^VERSION = "[0-9]+\.[0-9]+\.[0-9]+"\s*$'),
    re.compile(r"^end\s*$"),
)


class ClosureError(RuntimeError):
    pass


def _profile_config(profile: str) -> dict[str, Any]:
    if not isinstance(profile, str) or profile not in SOURCE_CLOSURE_PROFILES:
        raise ClosureError(f"unknown source-closure profile: {profile!r}")
    return SOURCE_CLOSURE_PROFILES[profile]


def _require_ready_profile(profile: str) -> dict[str, Any]:
    config = _profile_config(profile)
    if not config["ready"]:
        raise ClosureError(
            f"{profile} is unavailable: exact local and external require-edge counts are not frozen"
        )
    return config


def _require_legacy_runner_profile(profile: str) -> None:
    if profile == PROJECT_NOMINAL_SOURCE_PROFILE:
        raise ClosureError(
            f"{profile} is manifest-only; the legacy candidate/Pin baseline runner is not admitted"
        )


def _allowed_output_roots(repo_root: Path, profile: str) -> tuple[Path, ...]:
    _require_ready_profile(profile)
    if profile == CASE_WHEN_PROFILE:
        return ((repo_root / ".cache/oracle/verification/case-when-design/closure").resolve(),)
    if profile == PROPERTY_NOMINAL_PROFILE:
        return ((repo_root / ".cache/oracle/verification/property-nominal-member-design/preparation/source-closure").resolve(),)
    if profile == NOMINAL_CONSTANT_PROFILE:
        return ((repo_root / ".cache/oracle/verification/nominal-constant-design/preparation/source-closure").resolve(),)
    if profile == UNION_TYPE_PROFILE:
        return ((repo_root / ".cache/oracle/verification/union-type-design/preparation/source-closure").resolve(),)
    if profile == POSTFIX_INDEX_READ_PROFILE:
        return ((repo_root / ".cache/oracle/verification/postfix-index-read-design/preparation/source-closure").resolve(),)
    if profile == VISIBILITY_RECEIVER_METHOD_PROFILE:
        return ((repo_root / ".cache/oracle/verification/visibility-receiver-method-design/preparation/source-closure").resolve(),)
    if profile == VISIBILITY_RECEIVER_CLASS_VARIABLE_PROFILE:
        return ((repo_root / ".cache/oracle/verification/visibility-receiver-class-variable-design/preparation/source-closure").resolve(),)
    if profile == RECEIVER_SHORTHAND_SOURCE_PROFILE:
        return ((repo_root / ".cache/oracle/verification/visibility-receiver-class-variable-design/preparation/receiver-shorthand-source-closure-green").resolve(),)
    if profile == TOP_LEVEL_PATH_RECEIVER_CALL_SOURCE_PROFILE:
        return ((repo_root / ".cache/oracle/vertical-v1-20261005-01/next-frontier/top-level-path-receiver-call/source-closure-v1").resolve(),)
    if profile == OWNER_STATIC_METHOD_SOURCE_PROFILE:
        return ((repo_root / ".cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/source-closure-v1").resolve(),)
    if profile == COMPILE_SESSION_SOURCE_PROFILE:
        return ((repo_root / ".cache/oracle/verification/compile-session/source-closure").resolve(),)
    if profile == PROJECT_NOMINAL_SOURCE_PROFILE:
        return ((repo_root / ".cache/oracle/verification/project-nominal/source-closure").resolve(),)
    return (
        (repo_root / ".cache/oracle/verification/bootstrap-source-inventory").resolve(),
        (repo_root / ".cache/oracle/verification/nil-predicate-integration").resolve(),
        (repo_root / ".cache/oracle/verification/nilable-cast-integration").resolve(),
        (repo_root / ".cache/oracle/verification/class-variable-call-block-implementation/closure").resolve(),
    )


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _baseline_input_identity(root: Path, *, profile: str = DEFAULT_PROFILE) -> list[dict[str, Any]]:
    identities = []
    relative_paths = list(BASELINE_INPUT_PATHS)
    for pattern in BASELINE_INPUT_GLOBS:
        matches = sorted(path.relative_to(root).as_posix() for path in root.glob(pattern) if path.is_file())
        if not matches:
            raise ClosureError(f"baseline input pattern matched no files: {pattern}")
        relative_paths.extend(matches)
    if len(relative_paths) != len(set(relative_paths)):
        raise ClosureError("baseline input paths contain duplicates")
    for relative in relative_paths:
        path = root / relative
        try:
            data = path.read_bytes()
        except OSError as exc:
            raise ClosureError(f"cannot read baseline input {relative}: {exc}") from exc
        identities.append({"path": relative, "bytes": len(data), "sha256": sha256_bytes(data)})
    return identities


def canonical_json(value: Any) -> bytes:
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def repository_root() -> Path:
    return Path(__file__).resolve().parents[2]


def _is_word(character: str) -> bool:
    return bool(character) and (character.isalnum() or character in "_?!")


def _keyword_at(source: str, offset: int, keyword: str) -> bool:
    if not source.startswith(keyword, offset):
        return False
    before = source[offset - 1] if offset else ""
    after_offset = offset + len(keyword)
    after = source[after_offset] if after_offset < len(source) else ""
    return not _is_word(before) and not _is_word(after)


def _code_keywords(source: str, keyword: str) -> list[int]:
    """Find code occurrences while masking comments and ordinary strings.

    This is intentionally not a Crystal lexer. Heredocs are rejected, and
    interpolation is scanned as code, so an unfamiliar construct cannot
    silently contribute a require edge.
    """
    found: list[int] = []

    def scan_string(offset: int, quote: str) -> int:
        cursor = offset + 1
        while cursor < len(source):
            char = source[cursor]
            if char == "\\":
                cursor += 2
                continue
            if quote == '"' and source.startswith("#{", cursor):
                cursor = scan_code(cursor + 2, interpolation=True)
                continue
            if char == quote:
                return cursor + 1
            cursor += 1
        raise ClosureError("unterminated string makes the require header ambiguous")

    def scan_code(offset: int, interpolation: bool = False) -> int:
        cursor = offset
        depth = 1 if interpolation else 0
        while cursor < len(source):
            char = source[cursor]
            if char == "#":
                newline = source.find("\n", cursor)
                if newline < 0:
                    if interpolation:
                        raise ClosureError("unterminated interpolation comment makes the require header ambiguous")
                    return len(source)
                cursor = newline + 1
                continue
            if char in ('"', "'"):
                cursor = scan_string(cursor, char)
                continue
            if char == "%" and PERCENT_LITERAL_START.match(source, cursor):
                raise ClosureError("percent literal syntax makes the require header ambiguous")
            if source.startswith("<<", cursor) and re.match(r"<<-?[A-Za-z_][A-Za-z0-9_]*", source[cursor:]):
                raise ClosureError("heredoc syntax makes the require header ambiguous")
            if interpolation and char == "{":
                depth += 1
                cursor += 1
                continue
            if interpolation and char == "}":
                depth -= 1
                cursor += 1
                if depth == 0:
                    return cursor
                continue
            if _keyword_at(source, cursor, keyword):
                found.append(cursor)
                cursor += len(keyword)
                continue
            cursor += 1
        if interpolation:
            raise ClosureError("unterminated string interpolation makes the require header ambiguous")
        return cursor

    scan_code(0)
    return found


def _line_for_offset(source: str, offset: int) -> int:
    return source.count("\n", 0, offset)


def _line_is_comment_or_blank(line: str) -> bool:
    stripped = line.strip()
    return not stripped or stripped.startswith("#")


def _header_requires(source: str, *, is_root: bool) -> list[tuple[int, str]]:
    positions = _code_keywords(source, "require")
    lines = source.splitlines()
    directive = re.compile(r'^\s*require\s+"([A-Za-z0-9_./-]+)"\s*(?:#.*)?$')
    require_lines: dict[int, str] = {}
    for position in positions:
        line_number = _line_for_offset(source, position)
        if line_number >= len(lines):
            raise ClosureError("require keyword lies outside a complete source line")
        match = directive.fullmatch(lines[line_number])
        if match is None:
            raise ClosureError(f"dynamic or non-header require at line {line_number + 1}")
        if line_number in require_lines:
            raise ClosureError(f"multiple require directives on line {line_number + 1}")
        require_lines[line_number] = match.group(1)

    cursor = 0
    while cursor < len(lines) and _line_is_comment_or_blank(lines[cursor]):
        cursor += 1

    if is_root and cursor < len(lines) and ROOT_PRELUDE[0].fullmatch(lines[cursor].strip()):
        for expected in ROOT_PRELUDE:
            if cursor >= len(lines) or not expected.fullmatch(lines[cursor].strip()):
                raise ClosureError("root module/version prelude differs from the reviewed literal wrapper")
            cursor += 1
        while cursor < len(lines) and _line_is_comment_or_blank(lines[cursor]):
            cursor += 1

    directives: list[tuple[int, str]] = []
    while cursor < len(lines):
        if _line_is_comment_or_blank(lines[cursor]):
            cursor += 1
            continue
        match = directive.fullmatch(lines[cursor])
        if match is None:
            break
        directives.append((cursor, match.group(1)))
        cursor += 1

    header_lines = {line for line, _ in directives}
    hidden = sorted(set(require_lines) - header_lines)
    if hidden:
        raise ClosureError(f"require appears outside the permitted source header at line {hidden[0] + 1}")
    # A directive-looking physical line inside a string is ambiguous even
    # though the code scanner correctly masked its text.
    for line_number, line in enumerate(lines):
        if re.match(r"^\s*require\b", line) and line_number not in header_lines:
            raise ClosureError(f"directive-like text outside the permitted header at line {line_number + 1}")
    if set(require_lines) != header_lines:
        raise ClosureError("require keyword accounting differs from the literal header")
    return directives


def _canonical_source_path(repo_root: Path, owner: Path, literal: str) -> Path:
    if not (literal.startswith("./") or literal.startswith("../")):
        raise ClosureError(f"local require must be relative: {literal}")
    if literal.endswith(".cr"):
        raise ClosureError(f"require must omit the source extension: {literal}")
    if any(char in literal for char in ("*", "?", "[", "]", "\\", "$", "{" , "}")):
        raise ClosureError(f"unsupported path syntax in require: {literal}")
    source_root = (repo_root / "src").resolve(strict=True)
    owner_path = owner.resolve(strict=True)
    candidate = Path(os.path.normpath(str(owner_path.parent / f"{literal}.cr")))
    try:
        lexical_relative = candidate.relative_to(source_root)
    except ValueError as exc:
        raise ClosureError(f"local require escapes the production source root: {literal}") from exc
    current = source_root
    for part in lexical_relative.parts:
        current = current / part
        if current.is_symlink():
            raise ClosureError(f"symlink in local require path is not allowed: {literal}")
    try:
        resolved = candidate.resolve(strict=True)
    except OSError as exc:
        raise ClosureError(f"unresolved local require: {literal}") from exc
    if resolved != candidate:
        raise ClosureError(f"non-canonical local require path: {literal}")
    if not resolved.is_file() or resolved.suffix != ".cr":
        raise ClosureError(f"local require does not resolve to a .cr source: {literal}")
    return resolved


def _git_metadata(repo_root: Path, members: list[dict[str, Any]]) -> dict[str, Any]:
    def git(*args: str) -> str:
        try:
            result = subprocess.run(
                ["git", *args], cwd=repo_root, check=True, stdout=subprocess.PIPE,
                stderr=subprocess.PIPE, text=True,
            )
        except (OSError, subprocess.CalledProcessError) as exc:
            raise ClosureError(f"cannot read Git metadata: {exc}") from exc
        return result.stdout

    paths = [member["path"] for member in members]
    head = git("rev-parse", "HEAD").strip()
    dirty_output = git("status", "--porcelain", "--untracked-files=all", "--", *paths)
    dirty = [line[3:] for line in dirty_output.splitlines() if line]
    return {"head": head, "repo_root": str(repo_root.resolve()), "dirty_source_paths": dirty}


def enumerate_closure(
    repo_root: Path | None = None,
    *,
    enforce_inventory: bool = True,
    profile: str = DEFAULT_PROFILE,
) -> dict[str, Any]:
    profile_config = _require_ready_profile(profile)
    profile_members = profile_config["members"]
    profile_local_edges = profile_config["local_edges"]
    profile_external_edges = profile_config["external_edges"]
    profile_external_names = profile_config["external_names"]
    profile_max_bytes = profile_config["max_closure_bytes"]
    root = (repo_root or repository_root()).resolve(strict=True)
    lexical_source_root = root / "src"
    if lexical_source_root.is_symlink():
        raise ClosureError("production source root may not be a symlink")
    source_root = lexical_source_root.resolve(strict=True)
    root_file = (source_root / "adamas_v2.cr").resolve(strict=True)
    lexical_root_file = source_root / "adamas_v2.cr"
    if lexical_root_file.is_symlink() or not root_file.is_file():
        raise ClosureError("production require root must be a regular source file")

    members: list[dict[str, Any]] = []
    local_edges: list[dict[str, Any]] = []
    external_edges: list[dict[str, Any]] = []
    visited: set[Path] = set()
    active: list[Path] = []
    total_bytes = 0

    def visit(path: Path) -> None:
        nonlocal total_bytes
        canonical = path.resolve(strict=True)
        if canonical in active:
            cycle = active[active.index(canonical):] + [canonical]
            rendered = " -> ".join(item.relative_to(root).as_posix() for item in cycle)
            raise ClosureError(f"local require cycle: {rendered}")
        if canonical in visited:
            return
        try:
            relative = canonical.relative_to(root).as_posix()
        except ValueError as exc:
            raise ClosureError("production source escaped the repository root") from exc
        data = canonical.read_bytes()
        if len(data) > MAX_SOURCE_BYTES:
            raise ClosureError(f"source exceeds {MAX_SOURCE_BYTES} byte per-file cap: {relative}")
        total_bytes += len(data)
        if total_bytes > profile_max_bytes:
            raise ClosureError(f"source closure exceeds {profile_max_bytes} byte total cap")
        try:
            source = data.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise ClosureError(f"source require header is not valid UTF-8: {relative}") from exc

        members.append({"order": len(members), "path": relative, "bytes": len(data), "sha256": sha256_bytes(data)})
        active.append(canonical)
        directives = _header_requires(source, is_root=canonical == root_file)
        for ordinal, (line_number, literal) in enumerate(directives):
            edge = {"from": relative, "ordinal": ordinal, "line": line_number + 1, "literal": literal}
            if literal.startswith("./") or literal.startswith("../"):
                target = _canonical_source_path(root, canonical, literal)
                edge["to"] = target.relative_to(root).as_posix()
                local_edges.append(edge)
                visit(target)
            else:
                if literal not in EXTERNAL_REQUIRES:
                    possible = (source_root / f"{literal}.cr").resolve(strict=False)
                    if possible.exists():
                        raise ClosureError(f"bare require ambiguously resolves inside src: {literal}")
                    raise ClosureError(f"unreviewed bare external require: {literal}")
                external_edges.append(edge)
        active.pop()
        visited.add(canonical)

    visit(root_file)
    if len(members) > profile_members:
        raise ClosureError(f"source closure exceeds immutable {profile_members} member denominator")
    external_names = {edge["literal"] for edge in external_edges}
    if enforce_inventory and (
        len(members) != profile_members or len(local_edges) != profile_local_edges or
        len(external_edges) != profile_external_edges or len(external_names) != profile_external_names
    ):
        raise ClosureError(
            f"source closure changed from reviewed inventory: {len(members)} members, "
            f"{len(local_edges)} local and {len(external_edges)} external edges over {len(external_names)} names; "
            f"expected {profile_members}/{profile_local_edges}/{profile_external_edges}/{profile_external_names}"
        )
    closure = {
        "root": "src/adamas_v2.cr",
        "members": members,
        "local_edges": local_edges,
        "external_edges": external_edges,
        "counts": {
            "members": len(members),
            "local_edges": len(local_edges),
            "external_edges": len(external_edges),
            "external_names": len(external_names),
            "source_bytes": total_bytes,
        },
    }
    manifest = {
        "schema": profile_config["schema"],
        "git": _git_metadata(root, members),
        "closure": closure,
        "limits": {
            "members": profile_members,
            "source_bytes_each": MAX_SOURCE_BYTES,
            "source_bytes_total": profile_max_bytes,
            "adapter_timeout_seconds": ADAPTER_TIMEOUT_SECONDS,
            "captured_output_bytes": MAX_CAPTURE_BYTES,
            "kind_sample_each": SAMPLE_LIMIT,
        },
        "pin": {"version": "1.21.1", "commit": PIN, "tree": PIN_TREE},
    }
    if profile != DEFAULT_PROFILE:
        manifest["profile"] = profile
    manifest["closure_sha256"] = sha256_bytes(canonical_json(closure))
    manifest["manifest_sha256"] = sha256_bytes(canonical_json(manifest))
    return manifest


def validate_manifest_document(
    manifest: dict[str, Any], *, profile: str = DEFAULT_PROFILE
) -> None:
    profile_config = _require_ready_profile(profile)
    profile_members = profile_config["members"]
    profile_local_edges = profile_config["local_edges"]
    profile_external_edges = profile_config["external_edges"]
    profile_external_names = profile_config["external_names"]
    profile_max_bytes = profile_config["max_closure_bytes"]
    if manifest.get("schema") != profile_config["schema"]:
        raise ClosureError("unsupported source-closure manifest schema")
    if profile != DEFAULT_PROFILE and manifest.get("profile") != profile:
        raise ClosureError("manifest profile does not match the requested source-closure profile")
    if profile == DEFAULT_PROFILE and "profile" in manifest:
        raise ClosureError("default source-closure manifest may not carry a profile")
    if manifest.get("pin") != {"version": "1.21.1", "commit": PIN, "tree": PIN_TREE}:
        raise ClosureError("manifest pin identity is not the accepted Crystal S0")
    if manifest.get("limits", {}).get("members") != profile_members:
        raise ClosureError("manifest may not change the immutable source denominator")
    observed = manifest.get("manifest_sha256")
    without_hash = dict(manifest)
    without_hash.pop("manifest_sha256", None)
    if observed != sha256_bytes(canonical_json(without_hash)):
        raise ClosureError("manifest digest does not match its contents")
    closure = manifest.get("closure")
    if not isinstance(closure, dict) or closure.get("root") != "src/adamas_v2.cr":
        raise ClosureError("manifest root is not the complete v2 source entrypoint")
    members = closure.get("members")
    local_edges = closure.get("local_edges")
    external_edges = closure.get("external_edges")
    if not isinstance(members, list) or len(members) != profile_members:
        raise ClosureError("manifest does not contain the complete immutable source set")
    if not isinstance(local_edges, list) or len(local_edges) != profile_local_edges:
        raise ClosureError("manifest local require-edge accounting differs from the reviewed closure")
    if not isinstance(external_edges, list) or len(external_edges) != profile_external_edges:
        raise ClosureError("manifest external require-edge accounting differs from the reviewed closure")
    paths = [member.get("path") for member in members if isinstance(member, dict)]
    if len(paths) != profile_members or len(set(paths)) != profile_members:
        raise ClosureError("manifest member paths are missing or duplicated")
    if [member.get("order") for member in members] != list(range(profile_members)):
        raise ClosureError("manifest member order is not a contiguous deterministic traversal")
    if closure.get("counts", {}).get("members") != profile_members:
        raise ClosureError("manifest count does not preserve all source members")
    if closure.get("counts", {}).get("local_edges") != profile_local_edges:
        raise ClosureError("manifest count does not preserve all local edges")
    external_names = {edge.get("literal") for edge in external_edges if isinstance(edge, dict)}
    if len(external_names) != profile_external_names or closure.get("counts", {}).get("external_edges") != profile_external_edges:
        raise ClosureError("manifest external require names or counts differ from the reviewed closure")
    total_bytes = sum(member.get("bytes", -1) for member in members if isinstance(member, dict))
    if total_bytes > profile_max_bytes or closure.get("counts", {}).get("source_bytes") != total_bytes:
        raise ClosureError("manifest byte total is invalid or exceeds the immutable closure cap")
    for member in members:
        if (
            not isinstance(member.get("path"), str) or not member["path"].startswith("src/") or
            not isinstance(member.get("bytes"), int) or member["bytes"] < 0 or member["bytes"] > MAX_SOURCE_BYTES or
            not isinstance(member.get("sha256"), str) or not re.fullmatch(r"[0-9a-f]{64}", member["sha256"])
        ):
            raise ClosureError("manifest member path, size, or hash is malformed")
    member_paths = set(paths)
    for edge in local_edges:
        if not isinstance(edge, dict) or edge.get("from") not in member_paths or edge.get("to") not in member_paths:
            raise ClosureError("manifest contains a local edge outside the complete source set")
    for edge in external_edges:
        if not isinstance(edge, dict) or edge.get("from") not in member_paths or edge.get("literal") not in EXTERNAL_REQUIRES:
            raise ClosureError("manifest contains an unreviewed external require edge")
    if manifest.get("closure_sha256") != sha256_bytes(canonical_json(closure)):
        raise ClosureError("closure digest does not match the manifest closure")


def verify_current_inputs(
    manifest: dict[str, Any],
    repo_root: Path | None = None,
    *,
    profile: str = DEFAULT_PROFILE,
) -> None:
    validate_manifest_document(manifest, profile=profile)
    root = (repo_root or repository_root()).resolve(strict=True)
    current = enumerate_closure(root, enforce_inventory=True, profile=profile)
    if current["closure_sha256"] != manifest["closure_sha256"]:
        raise ClosureError("source closure changed since manifest capture")
    if current.get("git") != manifest.get("git"):
        raise ClosureError("repository root, HEAD, or source worktree state changed since manifest capture")


def _validate_span(span: Any, source_size: int, label: str) -> None:
    if not isinstance(span, dict):
        raise ClosureError(f"{label} range must be an object")
    start = span.get("start_byte")
    end = span.get("end_byte")
    if type(start) is not int or type(end) is not int or start < 0 or end < start or end > source_size:
        raise ClosureError(f"{label} range is outside the source byte bounds")


def _validate_candidate_document_schema1(manifest: dict[str, Any], document: dict[str, Any]) -> None:
    if document.get("schema") != 1 or document.get("manifest_sha256") != manifest["manifest_sha256"]:
        raise ClosureError("candidate adapter document has the wrong schema or manifest")
    rows = document.get("members")
    expected = manifest["closure"]["members"]
    if not isinstance(rows, list):
        raise ClosureError("candidate adapter member records are not a list")
    by_path = _index_rows(rows, expected, "candidate")
    allowed = {"Complete", "Rejected", "Unsupported", "BudgetExceeded"}
    for member in expected:
        row = by_path[member["path"]]
        if row.get("source_sha256") != member["sha256"]:
            raise ClosureError(f"candidate source hash mismatch for {member['path']}")
        if row.get("status") not in allowed:
            raise ClosureError(f"candidate parser status is invalid for {member['path']}")
        if row.get("phase") not in {"eager_lexer", "parser", "complete"}:
            raise ClosureError(f"candidate phase is invalid for {member['path']}")
        if row.get("prefix_acceptance_inferred") is not False:
            raise ClosureError(f"candidate inferred prefix acceptance for {member['path']}")
        complete = row["status"] == "Complete"
        gate = row.get("lexical_gate")
        if not isinstance(gate, dict) or gate.get("selected") not in {"invalid_encoding", "lex_error", "lex_unsupported", "parser"}:
            raise ClosureError(f"candidate lexical gate evidence is malformed for {member['path']}")
        selected = gate["selected"]
        if complete and selected != "parser":
            raise ClosureError(f"complete candidate row has an eager lexical failure for {member['path']}")
        expected_phase = "complete" if complete else ("eager_lexer" if selected in {"invalid_encoding", "lex_error", "lex_unsupported"} else "parser")
        if row.get("phase") != expected_phase:
            raise ClosureError(f"candidate phase does not match its selected gate for {member['path']}")
        invalid_encoding = gate.get("invalid_encoding")
        first_error = gate.get("first_error")
        first_unsupported = gate.get("first_unsupported")
        lexical_diagnostics = (
            ("invalid_encoding", invalid_encoding),
            ("first_error", first_error),
            ("first_unsupported", first_unsupported),
        )
        for label, evidence in lexical_diagnostics:
            if evidence is None:
                continue
            if (
                not isinstance(evidence, dict) or
                not isinstance(evidence.get("code"), str) or not evidence["code"] or
                not isinstance(evidence.get("message"), str) or evidence.get("range") is None
            ):
                raise ClosureError(f"candidate lexical {label} diagnostic is incomplete for {member['path']}")
            _validate_span(evidence["range"], member["bytes"], f"candidate lexical {label} {member['path']}")

        # Lexer reports can contain both an error and a later unsupported item.
        # The parser selects only the first applicable gate, in this order.
        if invalid_encoding is not None:
            if selected != "invalid_encoding" or first_error is not None or first_unsupported is not None:
                raise ClosureError(f"candidate invalid-encoding gate conflicts with its diagnostics for {member['path']}")
        elif first_error is not None:
            if selected != "lex_error":
                raise ClosureError(f"candidate selected gate violates lexical-error priority for {member['path']}")
        elif first_unsupported is not None:
            if selected != "lex_unsupported":
                raise ClosureError(f"candidate selected gate violates unsupported-token priority for {member['path']}")
        elif selected != "parser":
            raise ClosureError(f"candidate selected lexical gate has no matching diagnostic for {member['path']}")
        if row.get("tree_present") is not complete or row.get("root_present") is not complete:
            raise ClosureError(f"candidate tree/root boundary is invalid for {member['path']}")
        issue = row.get("diagnostic")
        if complete and issue is not None:
            raise ClosureError(f"complete candidate row has a diagnostic for {member['path']}")
        if not complete and not isinstance(issue, dict):
            raise ClosureError(f"non-complete candidate row lacks a diagnostic for {member['path']}")
        if isinstance(issue, dict):
            if not isinstance(issue.get("code"), str) or not issue["code"] or not isinstance(issue.get("message"), str):
                raise ClosureError(f"candidate diagnostic lacks a code or message for {member['path']}")
            if issue.get("range") is None:
                raise ClosureError(f"candidate diagnostic lacks its byte range for {member['path']}")
            _validate_span(issue.get("range"), member["bytes"], f"candidate {member['path']}")
        inventory = row.get("node_kinds")
        if not isinstance(inventory, dict) or not isinstance(inventory.get("counts"), dict):
            raise ClosureError(f"candidate kind inventory is malformed for {member['path']}")
        sample = inventory.get("ordered_sample")
        if not isinstance(sample, list) or len(sample) > SAMPLE_LIMIT:
            raise ClosureError(f"candidate kind sample exceeds its cap for {member['path']}")
        if any(not isinstance(kind, str) for kind in sample):
            raise ClosureError(f"candidate kind sample contains a non-string kind for {member['path']}")
        node_count = inventory.get("node_count")
        counts = inventory["counts"]
        if not isinstance(inventory.get("sample_truncated"), bool) or type(node_count) is not int or node_count < 0:
            raise ClosureError(f"candidate node count is malformed for {member['path']}")
        if any(not isinstance(kind, str) or type(count) is not int or count < 0 for kind, count in counts.items()) or sum(counts.values()) != node_count:
            raise ClosureError(f"candidate kind counts are invalid for {member['path']}")
        if len(sample) > node_count or inventory["sample_truncated"] is not (node_count > len(sample)):
            raise ClosureError(f"candidate kind sample metadata is inconsistent for {member['path']}")
        if complete and node_count == 0:
            raise ClosureError(f"complete candidate row has an empty syntax tree for {member['path']}")
        if not complete and (node_count != 0 or counts or sample or inventory["sample_truncated"]):
            raise ClosureError(f"failed candidate row must not expose a syntax-tree inventory for {member['path']}")


def _contains_mapping_key(value: Any, key: str) -> bool:
    if isinstance(value, dict):
        return key in value or any(_contains_mapping_key(item, key) for item in value.values())
    if isinstance(value, list):
        return any(_contains_mapping_key(item, key) for item in value)
    return False


def _validate_candidate_document_schema2(manifest: dict[str, Any], document: dict[str, Any]) -> None:
    if document.get("schema") != 2 or document.get("manifest_sha256") != manifest["manifest_sha256"]:
        raise ClosureError("candidate adapter document has the wrong schema or manifest")
    rows = document.get("members")
    expected = manifest["closure"]["members"]
    if not isinstance(rows, list):
        raise ClosureError("candidate adapter member records are not a list")
    by_path = _index_rows(rows, expected, "candidate")
    allowed_statuses = {"Complete", "Rejected", "Unsupported", "BudgetExceeded"}
    allowed_phases = {"complete", "invalid_encoding", "parser_result"}
    expected_inventory_fields = {"invalid_encoding", "first_error", "first_unsupported"}

    for member in expected:
        path = member["path"]
        row = by_path[path]
        if row.get("source_sha256") != member["sha256"]:
            raise ClosureError(f"candidate source hash mismatch for {path}")
        status = row.get("status")
        if not isinstance(status, str) or status not in allowed_statuses:
            raise ClosureError(f"candidate parser status is invalid for {path}")
        phase = row.get("phase")
        if not isinstance(phase, str) or phase not in allowed_phases:
            raise ClosureError(f"candidate schema-2 phase is invalid for {path}")
        if row.get("prefix_acceptance_inferred") is not False:
            raise ClosureError(f"candidate inferred prefix acceptance for {path}")
        if "lexical_gate" in row:
            raise ClosureError(f"candidate schema-2 row contains legacy lexical_gate for {path}")
        if _contains_mapping_key(row, "selected"):
            raise ClosureError(f"candidate schema-2 row contains legacy selected field for {path}")

        inventory = row.get("eager_lexer_inventory")
        if not isinstance(inventory, dict) or set(inventory) != expected_inventory_fields:
            raise ClosureError(f"candidate eager lexer inventory is malformed for {path}")
        invalid_encoding = inventory["invalid_encoding"]
        first_error = inventory["first_error"]
        first_unsupported = inventory["first_unsupported"]
        for label, evidence in (
            ("invalid_encoding", invalid_encoding),
            ("first_error", first_error),
            ("first_unsupported", first_unsupported),
        ):
            if evidence is None:
                continue
            if (
                not isinstance(evidence, dict) or
                not isinstance(evidence.get("code"), str) or not evidence["code"] or
                not isinstance(evidence.get("message"), str) or evidence.get("range") is None
            ):
                raise ClosureError(f"candidate eager {label} observation is incomplete for {path}")
            if label == "first_error" and evidence.get("kind") != "LexError":
                raise ClosureError(f"candidate eager first_error kind is invalid for {path}")
            if label == "first_error" and evidence.get("code") not in LEX_ERROR_CODES:
                raise ClosureError(f"candidate eager first_error code is invalid for {path}")
            if label == "first_unsupported" and (
                evidence.get("kind") != "LexUnsupported" or evidence.get("code") not in {"Context", "Syntax"}
            ):
                raise ClosureError(f"candidate eager first_unsupported kind is invalid for {path}")
            if label == "invalid_encoding" and evidence.get("code") != "InvalidEncoding":
                raise ClosureError(f"candidate eager invalid_encoding code is invalid for {path}")
            _validate_span(evidence["range"], member["bytes"], f"candidate eager {label} {path}")

        complete = row["status"] == "Complete"
        issue = row.get("diagnostic")
        if complete:
            if phase != "complete":
                raise ClosureError(f"complete candidate row has a non-complete phase for {path}")
            if issue is not None:
                raise ClosureError(f"complete candidate row has a diagnostic for {path}")
            if invalid_encoding is not None or first_error is not None:
                raise ClosureError(f"complete candidate row has an eager terminal inventory for {path}")
        else:
            if phase == "complete":
                raise ClosureError(f"non-complete candidate row has a complete phase for {path}")
            if not isinstance(issue, dict):
                raise ClosureError(f"non-complete candidate row lacks a diagnostic for {path}")
            if not isinstance(issue.get("code"), str) or not issue["code"] or not isinstance(issue.get("message"), str):
                raise ClosureError(f"candidate diagnostic lacks a code or message for {path}")
            if issue["code"] not in PARSE_ISSUE_CODES:
                raise ClosureError(f"candidate diagnostic code is invalid for {path}")
            if issue.get("range") is None:
                raise ClosureError(f"candidate diagnostic lacks its byte range for {path}")
            _validate_span(issue["range"], member["bytes"], f"candidate {path}")
            if phase == "invalid_encoding":
                if row["status"] != "Rejected" or issue["code"] != "InvalidEncoding":
                    raise ClosureError(f"invalid_encoding phase disagrees with Parser status or code for {path}")
                if invalid_encoding is None or first_error is not None or first_unsupported is not None:
                    raise ClosureError(f"invalid_encoding inventory is not exclusive for {path}")
                if (
                    invalid_encoding["code"] != issue["code"] or
                    invalid_encoding["message"] != issue["message"] or
                    invalid_encoding["range"] != issue["range"]
                ):
                    raise ClosureError(f"invalid_encoding inventory disagrees with Parser diagnostic for {path}")
            else:
                if issue["code"] == "InvalidEncoding":
                    raise ClosureError(f"parser_result phase hides global invalid-encoding priority for {path}")
                if invalid_encoding is not None:
                    raise ClosureError(f"parser_result phase has invalid_encoding inventory for {path}")

        if row.get("tree_present") is not complete or row.get("root_present") is not complete:
            raise ClosureError(f"candidate tree/root boundary is invalid for {path}")
        node_inventory = row.get("node_kinds")
        if not isinstance(node_inventory, dict) or not isinstance(node_inventory.get("counts"), dict):
            raise ClosureError(f"candidate kind inventory is malformed for {path}")
        sample = node_inventory.get("ordered_sample")
        if not isinstance(sample, list) or len(sample) > SAMPLE_LIMIT:
            raise ClosureError(f"candidate kind sample exceeds its cap for {path}")
        if any(not isinstance(kind, str) for kind in sample):
            raise ClosureError(f"candidate kind sample contains a non-string kind for {path}")
        node_count = node_inventory.get("node_count")
        counts = node_inventory["counts"]
        if not isinstance(node_inventory.get("sample_truncated"), bool) or type(node_count) is not int or node_count < 0:
            raise ClosureError(f"candidate node count is malformed for {path}")
        if any(not isinstance(kind, str) or type(count) is not int or count < 0 for kind, count in counts.items()) or sum(counts.values()) != node_count:
            raise ClosureError(f"candidate kind counts are invalid for {path}")
        if len(sample) > node_count or node_inventory["sample_truncated"] is not (node_count > len(sample)):
            raise ClosureError(f"candidate kind sample metadata is inconsistent for {path}")
        if complete and node_count == 0:
            raise ClosureError(f"complete candidate row has an empty syntax tree for {path}")
        if not complete and (node_count != 0 or counts or sample or node_inventory["sample_truncated"]):
            raise ClosureError(f"failed candidate row must not expose a syntax-tree inventory for {path}")


def validate_candidate_document(manifest: dict[str, Any], document: dict[str, Any]) -> None:
    schema = document.get("schema")
    if schema == 1:
        _validate_candidate_document_schema1(manifest, document)
    elif schema == 2:
        _validate_candidate_document_schema2(manifest, document)
    else:
        raise ClosureError("candidate adapter document has the wrong schema or manifest")


def candidate_eager_lexer_observations(row: dict[str, Any]) -> dict[str, bool]:
    inventory = row["eager_lexer_inventory"]
    return {
        "invalid_encoding": inventory["invalid_encoding"] is not None,
        "lex_error_observed": inventory["first_error"] is not None,
        "lex_unsupported_observed": inventory["first_unsupported"] is not None,
    }


def candidate_eager_lexer_observation_counts(rows: list[dict[str, Any]]) -> dict[str, int]:
    counts = {
        "invalid_encoding": 0,
        "lex_error_observed": 0,
        "lex_unsupported_observed": 0,
    }
    for row in rows:
        for name, observed in candidate_eager_lexer_observations(row).items():
            counts[name] += int(observed)
    return counts


def validate_pin_document(manifest: dict[str, Any], document: dict[str, Any]) -> None:
    if document.get("schema") != 1 or document.get("manifest_sha256") != manifest["manifest_sha256"] or document.get("pin") != PIN:
        raise ClosureError("pin adapter document has the wrong schema or manifest")
    rows = document.get("members")
    expected = manifest["closure"]["members"]
    if not isinstance(rows, list):
        raise ClosureError("pin adapter member records are not a list")
    by_path = _index_rows(rows, expected, "pin")
    for member in expected:
        row = by_path[member["path"]]
        if row.get("source_sha256") != member["sha256"]:
            raise ClosureError(f"pin source hash mismatch for {member['path']}")
        if row.get("parse_status") not in {"accepted", "rejected"}:
            raise ClosureError(f"pin parse status is invalid for {member['path']}")
        if row.get("full_projection_status") != "open":
            raise ClosureError(f"pin row overclaims AST projection for {member['path']}")
        inventory = row.get("node_kinds")
        if row["parse_status"] == "accepted":
            if row.get("diagnostic") is not None:
                raise ClosureError(f"accepted pin row has a diagnostic for {member['path']}")
            if not isinstance(inventory, dict) or not isinstance(inventory.get("counts"), dict):
                raise ClosureError(f"accepted pin row lacks a kind inventory for {member['path']}")
            sample = inventory.get("ordered_sample")
            if not isinstance(sample, list) or len(sample) > SAMPLE_LIMIT:
                raise ClosureError(f"pin kind sample exceeds its cap for {member['path']}")
            if any(not isinstance(kind, str) for kind in sample):
                raise ClosureError(f"pin kind sample contains a non-string kind for {member['path']}")
            node_count = inventory.get("node_count")
            counts = inventory["counts"]
            if type(node_count) is not int or node_count <= 0 or any(not isinstance(kind, str) or type(count) is not int or count < 0 for kind, count in counts.items()) or sum(counts.values()) != node_count:
                raise ClosureError(f"pin kind counts are invalid for {member['path']}")
            if len(sample) > node_count or inventory.get("sample_truncated") is not (node_count > len(sample)):
                raise ClosureError(f"pin kind sample metadata is inconsistent for {member['path']}")
        elif inventory is not None:
            raise ClosureError(f"rejected pin row must not expose an AST inventory for {member['path']}")
        if row["parse_status"] == "rejected":
            diagnostic = row.get("diagnostic")
            if (
                not isinstance(diagnostic, dict) or
                diagnostic.get("kind") not in {"Crystal::SyntaxException", "InvalidByteSequenceError"} or
                not isinstance(diagnostic.get("message"), str) or
                not isinstance(diagnostic.get("range_note"), str)
            ):
                raise ClosureError(f"rejected pin row lacks its real parser diagnostic for {member['path']}")
            if diagnostic.get("range") is not None:
                raise ClosureError(f"pin diagnostic invents an unavailable byte range for {member['path']}")
            if diagnostic["kind"] == "Crystal::SyntaxException":
                if type(diagnostic.get("line")) is not int or diagnostic["line"] < 1 or type(diagnostic.get("column")) is not int or diagnostic["column"] < 1:
                    raise ClosureError(f"pin syntax diagnostic lost its actual line/column for {member['path']}")
                size = diagnostic.get("size")
                if size is not None and (type(size) is not int or size < 0):
                    raise ClosureError(f"pin syntax diagnostic has an invalid size for {member['path']}")
            else:
                if diagnostic.get("line") is not None or diagnostic.get("column") is not None or diagnostic.get("size") is not None:
                    raise ClosureError(f"pin encoding diagnostic invented unavailable coordinates for {member['path']}")
        elif row.get("diagnostic") is not None:
            raise ClosureError(f"accepted pin row must not have a diagnostic for {member['path']}")


def _index_rows(rows: list[Any], expected: list[dict[str, Any]], label: str) -> dict[str, dict[str, Any]]:
    indexed: dict[str, dict[str, Any]] = {}
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get("path"), str):
            raise ClosureError(f"{label} row is not keyed by a source path")
        if row["path"] in indexed:
            raise ClosureError(f"{label} emitted a duplicate source row: {row['path']}")
        indexed[row["path"]] = row
    expected_paths = {member["path"] for member in expected}
    if set(indexed) != expected_paths:
        raise ClosureError(f"{label} rows do not match the complete immutable source denominator")
    return indexed


def _load_json(path: Path) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ClosureError(f"cannot read JSON document {path}: {exc}") from exc
    if not isinstance(value, dict):
        raise ClosureError(f"JSON document root must be an object: {path}")
    return value


def _atomic_write(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + f".tmp-{os.getpid()}")
    temporary.write_bytes(data)
    os.replace(temporary, path)


def _run_adapter(
    command: list[str], *, cwd: Path, env: dict[str, str], label: str,
    output_dir: Path, stem: str,
) -> tuple[dict[str, Any], dict[str, Any]]:
    started = time.monotonic()
    try:
        from compare_native_slice import run_bounded

        result = run_bounded(command, cwd=cwd, env=env, timeout=ADAPTER_TIMEOUT_SECONDS, label=label)
    except Exception as exc:
        failed = {
            "argv": command,
            "exit_code": None,
            "elapsed_seconds": round(time.monotonic() - started, 3),
            "failure": str(exc),
        }
        _atomic_write(output_dir / f"{stem}.run.json", canonical_json(failed) + b"\n")
        raise ClosureError(f"{label} failed outside parser status: {exc}") from exc
    elapsed = time.monotonic() - started
    stdout_bytes = result.stdout.encode("utf-8")
    stderr_bytes = result.stderr.encode("utf-8")
    stdout_name = f"{stem}.stdout.json"
    stderr_name = f"{stem}.stderr.log"
    _atomic_write(output_dir / stdout_name, stdout_bytes)
    _atomic_write(output_dir / stderr_name, stderr_bytes)
    record = {
        "argv": command,
        "exit_code": result.returncode,
        "elapsed_seconds": round(elapsed, 3),
        "stdout_sha256": sha256_bytes(stdout_bytes),
        "stderr_sha256": sha256_bytes(stderr_bytes),
        "stdout_bytes": len(stdout_bytes),
        "stderr_bytes": len(stderr_bytes),
        "stdout_log": stdout_name,
        "stderr_log": stderr_name,
    }
    _atomic_write(output_dir / f"{stem}.run.json", canonical_json(record) + b"\n")
    if result.returncode != 0:
        raise ClosureError(f"{label} exited {result.returncode}; logs and run record were preserved")
    try:
        document = json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        raise ClosureError(f"{label} emitted invalid JSON: {exc}") from exc
    if not isinstance(document, dict):
        raise ClosureError(f"{label} output root must be an object")
    return document, record


def _pinned_paths(root: Path, oracle: dict[str, Any]) -> tuple[Path, Path, Path]:
    root = root.resolve(strict=True)
    cache_entry = root / ".cache"
    try:
        cache_root = cache_entry.resolve(strict=True)
    except (OSError, RuntimeError) as exc:
        raise ClosureError(f"pinned S0 cache root cannot be resolved: {exc}") from exc
    if not cache_root.is_dir():
        raise ClosureError("pinned S0 cache root is not a directory")

    if oracle.get("commit") != PIN or oracle.get("tree") != PIN_TREE:
        raise ClosureError("oracle manifest pin identity changed")

    pin_root = cache_root / "oracle" / f"crystal-{PIN}" / "source"
    crystal = pin_root / ".build" / "crystal"
    for target in (crystal, pin_root / "src", pin_root / "lib"):
        current = cache_root
        for part in target.relative_to(cache_root).parts:
            current = current / part
            if current.is_symlink():
                raise ClosureError("pinned S0 cache artifact path contains a symlink")
    if not crystal.is_file():
        raise ClosureError("pinned S0 compiler path is not the exact manifested source artifact")
    if not (pin_root / "src").is_dir() or not (pin_root / "lib").is_dir():
        raise ClosureError("pinned S0 source or library path is not a directory")
    return crystal, pin_root / "src", pin_root / "lib"


def _verify_pinned_paths_unchanged(
    root: Path,
    oracle: dict[str, Any],
    expected: tuple[Path, Path, Path],
) -> None:
    current = _pinned_paths(root, oracle)
    if current != expected:
        raise ClosureError("pinned S0 cache root changed during the baseline run")


def run_baseline(
    manifest_path: Path,
    output_dir: Path,
    repo_root: Path | None = None,
    *,
    profile: str = DEFAULT_PROFILE,
) -> dict[str, Any]:
    _require_legacy_runner_profile(profile)
    _require_ready_profile(profile)
    root = (repo_root or repository_root()).resolve(strict=True)
    manifest = _load_json(manifest_path)
    validate_manifest_document(manifest, profile=profile)
    verify_current_inputs(manifest, root, profile=profile)
    resolved_output = output_dir.resolve()
    allowed_output_roots = _allowed_output_roots(root, profile)
    if not any(resolved_output == allowed or allowed in resolved_output.parents for allowed in allowed_output_roots):
        raise ClosureError("baseline outputs must remain in an approved ignored source-inventory scratch directory")
    output_dir.mkdir(parents=True, exist_ok=True)

    oracle_manifest_path = root / "tools" / "oracle" / "oracle-manifest.json"
    oracle = _load_json(oracle_manifest_path)
    crystal, pin_src, pin_lib = _pinned_paths(root, oracle["oracle"])
    compiler_bytes = crystal.read_bytes()
    compiler_identity = {
        "path": f".cache/oracle/crystal-{PIN}/source/.build/crystal",
        "sha256": sha256_bytes(compiler_bytes),
        "bytes": len(compiler_bytes),
        "oracle_commit": oracle["oracle"]["commit"],
        "oracle_tree": oracle["oracle"]["tree"],
    }

    def verify_compiler_identity() -> None:
        _verify_pinned_paths_unchanged(root, oracle["oracle"], (crystal, pin_src, pin_lib))
        current_bytes = crystal.read_bytes()
        if len(current_bytes) != compiler_identity["bytes"] or sha256_bytes(current_bytes) != compiler_identity["sha256"]:
            raise ClosureError("pinned S0 compiler bytes changed during the baseline run")

    private = Path(tempfile.mkdtemp(prefix="adamas-source-closure-"))
    input_tools_before: list[dict[str, Any]] | None = None
    env = {
        "PATH": oracle["toolchain"]["seed_crystal"].rsplit("/", 1)[0] + ":/opt/homebrew/opt/llvm/bin:/usr/bin:/bin",
        "HOME": str(private / "home"),
        "TMPDIR": str(private / "tmp"),
        "CRYSTAL_CACHE_DIR": str(private / "crystal-cache"),
        "CRYSTAL_PATH": os.pathsep.join([str(root / "src"), str(pin_lib), str(pin_src)]),
        "SDKROOT": oracle["toolchain"]["sdkroot"],
        "DEVELOPER_DIR": oracle["toolchain"]["developer_dir"],
        "LC_ALL": "C",
        "LANG": "C",
    }
    for name in ("home", "tmp", "crystal-cache"):
        (private / name).mkdir(mode=0o700, parents=True, exist_ok=True)

    try:
        from compare_native_slice import run_bounded

        input_tools_before = _baseline_input_identity(root, profile=profile)

        def verify_input_tools() -> list[dict[str, Any]]:
            current = _baseline_input_identity(root, profile=profile)
            if current != input_tools_before:
                raise ClosureError("baseline adapter, harness, runner, or oracle manifest changed during the run")
            return current

        verify_command = [sys.executable, str(root / "scripts" / "prepare_oracle.py"), "--verify"]
        verify_started = time.monotonic()
        verify_result = run_bounded(
            verify_command, cwd=root, env=env, timeout=ADAPTER_TIMEOUT_SECONDS, label="pinned Crystal verification"
        )
        verify_stdout = verify_result.stdout.encode("utf-8")
        verify_stderr = verify_result.stderr.encode("utf-8")
        _atomic_write(output_dir / "oracle-verify.stdout.log", verify_stdout)
        _atomic_write(output_dir / "oracle-verify.stderr.log", verify_stderr)
        verify_record = {
            "argv": verify_command,
            "exit_code": verify_result.returncode,
            "elapsed_seconds": round(time.monotonic() - verify_started, 3),
            "stdout_sha256": sha256_bytes(verify_stdout),
            "stderr_sha256": sha256_bytes(verify_stderr),
            "stdout_bytes": len(verify_stdout),
            "stderr_bytes": len(verify_stderr),
            "stdout_log": "oracle-verify.stdout.log",
            "stderr_log": "oracle-verify.stderr.log",
        }
        _atomic_write(output_dir / "oracle-verify.run.json", canonical_json(verify_record) + b"\n")
        if verify_result.returncode != 0:
            raise ClosureError(f"pinned Crystal verification exited {verify_result.returncode}; logs were preserved")
        verify_current_inputs(manifest, root, profile=profile)
        verify_compiler_identity()
        verify_input_tools()

        adapter_manifest = output_dir / "source-closure-manifest.json"
        _atomic_write(adapter_manifest, canonical_json(manifest) + b"\n")
        verify_compiler_identity()
        candidate_command = [
            str(crystal), "run", str(root / "tools/candidate/source_closure_candidate.cr"),
            "--", str(adapter_manifest),
        ]
        pin_command = [
            str(crystal), "run", str(root / "tools/oracle/source_closure_pin.cr"),
            "--", str(adapter_manifest),
        ]
        candidate_doc, candidate_record = _run_adapter(
            candidate_command, cwd=root, env=env, label="candidate closure adapter",
            output_dir=output_dir, stem="candidate",
        )
        validate_candidate_document(manifest, candidate_doc)
        verify_compiler_identity()
        verify_input_tools()
        verify_current_inputs(manifest, root, profile=profile)
        pin_doc, pin_record = _run_adapter(
            pin_command, cwd=root, env=env, label="pinned closure adapter",
            output_dir=output_dir, stem="pin",
        )
        validate_pin_document(manifest, pin_doc)
        verify_compiler_identity()
        input_tools_after = verify_input_tools()
        verify_current_inputs(manifest, root, profile=profile)

        candidate_by_path = {row["path"]: row for row in candidate_doc["members"]}
        pin_by_path = {row["path"]: row for row in pin_doc["members"]}
        compared = []
        candidate_status_counts: dict[str, int] = {}
        candidate_phase_counts: dict[str, int] = {}
        pin_status_counts: dict[str, int] = {}

        def tally(counts: dict[str, int], value: str) -> None:
            counts[value] = counts.get(value, 0) + 1

        for member in manifest["closure"]["members"]:
            candidate = candidate_by_path[member["path"]]
            pinned = pin_by_path[member["path"]]
            tally(candidate_status_counts, candidate["status"])
            tally(candidate_phase_counts, candidate["phase"])
            tally(pin_status_counts, pinned["parse_status"])
            compared.append({
                "path": member["path"],
                "source_sha256": member["sha256"],
                "candidate_status": candidate["status"],
                "candidate_phase": candidate["phase"],
                "candidate_eager_lexer_observations": candidate_eager_lexer_observations(candidate),
                "candidate_node_count": candidate["node_kinds"]["node_count"],
                "pin_parse_status": pinned["parse_status"],
                "pin_node_count": (pinned["node_kinds"]["node_count"] if pinned["node_kinds"] is not None else None),
                "full_projection_status": pinned["full_projection_status"],
                "parity_status": "open",
            })
        result = {
            "schema": 2,
            "runner_status": "completed",
            "manifest_sha256": manifest["manifest_sha256"],
            "closure_sha256": manifest["closure_sha256"],
            "pin_verification": verify_record,
            "pin_compiler": compiler_identity,
            "input_tools_before": input_tools_before,
            "input_tools_after": input_tools_after,
            "candidate_status_counts": candidate_status_counts,
            "candidate_phase_counts": candidate_phase_counts,
            "candidate_eager_lexer_observation_counts": candidate_eager_lexer_observation_counts(candidate_doc["members"]),
            "pin_parse_status_counts": pin_status_counts,
            "candidate_run": candidate_record,
            "pin_run": pin_record,
            "members": compared,
        }
        result_bytes = canonical_json(result) + b"\n"
        if len(result_bytes) > MAX_CAPTURE_BYTES:
            raise ClosureError("combined baseline result exceeds the 1 MiB result cap")
        _atomic_write(output_dir / "source-closure-result.json", result_bytes)
        return result
    except Exception as exc:
        failure = {
            "schema": 2,
            "runner_status": "failed",
            "manifest_sha256": manifest.get("manifest_sha256"),
            "closure_sha256": manifest.get("closure_sha256"),
            "input_tools_before": input_tools_before,
            "error": str(exc),
        }
        _atomic_write(output_dir / "source-closure-result.json", canonical_json(failure) + b"\n")
        raise
    finally:
        # Private data is limited to compiler caches and temporary files created
        # by this invocation. Results and logs are retained in output_dir.
        import shutil

        shutil.rmtree(private, ignore_errors=True)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--profile", choices=sorted(SOURCE_CLOSURE_PROFILES), default=DEFAULT_PROFILE,
        help="explicit source-closure contract; the default remains the reviewed 50-member schema",
    )
    parser.add_argument("--manifest", type=Path, help="manifest path for adapter or baseline run")
    parser.add_argument("--manifest-only", action="store_true", help="write a source closure manifest without invoking a compiler")
    parser.add_argument("--output", type=Path, help="manifest output path or ignored baseline output directory")
    parser.add_argument("--run", action="store_true", help="run the candidate and pinned parser adapters")
    args = parser.parse_args(argv)
    try:
        if args.run:
            _require_legacy_runner_profile(args.profile)
        # Fail before path resolution, input reads, directory creation, or any
        # child process when a profile has not had its exact graph reviewed.
        _require_ready_profile(args.profile)
        root = repository_root()
        if args.manifest_only:
            if args.run or args.manifest is not None or args.output is None:
                raise ClosureError("--manifest-only requires only --output")
            resolved_output = args.output.resolve()
            allowed_output_roots = _allowed_output_roots(root, args.profile)
            if not any(resolved_output == allowed or allowed in resolved_output.parents for allowed in allowed_output_roots):
                raise ClosureError("manifest output must remain in an approved ignored source-inventory scratch directory")
            manifest = enumerate_closure(root, profile=args.profile)
            _atomic_write(args.output, canonical_json(manifest) + b"\n")
            summary = {
                "manifest_sha256": manifest["manifest_sha256"],
                "members": SOURCE_CLOSURE_PROFILES[args.profile]["members"],
            }
            if args.profile != DEFAULT_PROFILE:
                summary["profile"] = args.profile
            print(json.dumps(summary, sort_keys=True))
            return 0
        if args.run:
            if args.manifest is None or args.output is None:
                raise ClosureError("--run requires --manifest and --output")
            run_baseline(args.manifest, args.output, root, profile=args.profile)
            summary = {"runner_status": "completed", "output": str(args.output)}
            if args.profile != DEFAULT_PROFILE:
                summary["profile"] = args.profile
            print(json.dumps(summary, sort_keys=True))
            return 0
        raise ClosureError("select --manifest-only or --run")
    except (ClosureError, OSError, ValueError, KeyError) as exc:
        print(f"compare_source_closure: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
