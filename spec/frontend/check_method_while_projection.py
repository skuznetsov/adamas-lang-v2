#!/usr/bin/env python3
"""Pinned full-AST and scope-boundary controls for method-level While."""

from __future__ import annotations

import copy
from dataclasses import FrozenInstanceError, asdict, fields, replace
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import stat
import sys
import tempfile
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
WIRE_PATH = ROOT / "tools/candidate/source_span_candidate_wire.cr"
PIN_AST_PATH = ROOT / "tools/oracle/source_span_full_ast.cr"
LEX_SCAN_SOURCE_PATH = ROOT / "src/adamas_v2/frontend/lex_scan_candidate.cr"
FIXTURE_DIRECTORY = ROOT / "spec/frontend/fixtures/parser_source_span_full_file"
CRYSTAL_ROOT = ROOT / ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source"
CRYSTAL_BIN = CRYSTAL_ROOT / ".build/crystal"
FIXTURE_NAMES = (
    "method_while_finite",
    "method_while_nested",
    "method_while_semicolon",
)
DEF_SCHEMA = "call-block-full-ast-v1"
AST_SCHEMA = "generic-types-v2"
RETURN_WHILE_MODE = "return-while-method-v1"
RETURN_WHILE_FIXTURE_NAMES = (
    "return_while_direct",
    "return_while_nested",
    "return_while_elsif",
    "return_while_lex_scan_witness",
    "return_while_nonfinal_method",
)
RETURN_WHILE_EXPECTED_COUNTS = {
    "return_while_direct": 1,
    "return_while_nested": 2,
    "return_while_elsif": 2,
    "return_while_lex_scan_witness": 1,
    "return_while_nonfinal_method": 1,
}
RETURN_WHILE_INDEX_READ_MODE = "return-while-method-index-read-v1"
RETURN_WHILE_INDEX_READ_SCHEMA_TUPLE = (
    "source-span", "call-block-full-ast-v1", "generic-types-v2",
    RETURN_WHILE_INDEX_READ_MODE,
)
RETURN_WHILE_LEGACY_SCHEMA_TUPLE = (
    "source-span", "call-block-full-ast-v1", "generic-types-v2",
    RETURN_WHILE_MODE,
)
RETURN_WHILE_INDEX_READ_POSITIVE_NAMES = (
    *RETURN_WHILE_FIXTURE_NAMES,
    "return_while_index_read_unless",
    "return_while_index_read_five_routes",
)
RETURN_WHILE_INDEX_READ_NEGATIVE_NAME = "return_while_index_read_ungranted"
RETURN_WHILE_ARTIFACT_FIXTURE_NAMES = (
    *RETURN_WHILE_INDEX_READ_POSITIVE_NAMES,
    RETURN_WHILE_INDEX_READ_NEGATIVE_NAME,
)
RETURN_WHILE_INDEX_READ_EXPECTED_COUNTS = {
    "return_while_direct": (0, 0),
    "return_while_nested": (0, 0),
    "return_while_elsif": (0, 0),
    "return_while_lex_scan_witness": (4, 0),
    "return_while_nonfinal_method": (0, 0),
    "return_while_index_read_unless": (1, 0),
    "return_while_index_read_five_routes": (5, 0),
    "return_while_index_read_ungranted": (1, 1),
}
RETURN_WHILE_INDEX_READ_EXPECTED_RETURNS = {
    **RETURN_WHILE_EXPECTED_COUNTS,
    "return_while_index_read_unless": 1,
    "return_while_index_read_five_routes": 1,
    "return_while_index_read_ungranted": 1,
}
RETURN_WHILE_FORGED_GAP_FIXTURE = "return_while_forged_end_gap"
RETURN_WHILE_FORGED_GAP_SOURCE_SHA256 = "f423c4299cfed44c1a812cb87ff1357d6282e0ff1c802fb0fe2158c5e8c393fd"
LEX_SCAN_SOURCE_SHA256 = "43667c48c84dbe57b8e0c80569712cdb9d71c10da4015ad25fa99d6462accd06"
LEX_SCAN_METHOD_START = 3222
LEX_SCAN_METHOD_END = 3667
LEX_SCAN_METHOD_SHA256 = "ab4ea56077b6f98652187e4cae483d578d77988bd8b94c9f7a314a8ef6fa5a66"
LEX_SCAN_WRAPPER_PREFIX = b"class ReturnWhileLexScanWitness\n"
LEX_SCAN_WRAPPER_SUFFIX = b"end\n"
ARTIFACT_FILE_CAP_BYTES = 256 * 1024
ARTIFACT_TOTAL_CAP_BYTES = 4 * 1024 * 1024


class CheckError(ValueError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def _artifact_directory_from_args(argv: list[str]) -> Path | None:
    if not argv:
        return None
    require(
        len(argv) == 2 and argv[0] == "--artifact-dir",
        "usage: check_method_while_projection.py [--artifact-dir FRESH_ABSOLUTE_DIRECTORY]",
    )
    requested = Path(argv[1])
    require(requested.is_absolute(), "artifact directory must be an absolute path")
    require(str(requested) == os.path.normpath(str(requested)), "artifact directory path must be normalized")
    parent = requested.parent
    try:
        canonical_parent = parent.resolve(strict=True)
    except OSError as error:
        raise CheckError(f"artifact directory parent is unavailable: {error}") from error
    require(canonical_parent == parent and parent.is_dir(), "artifact directory parent must be canonical and existing")
    require(not os.path.lexists(requested), "artifact directory must be fresh and absent")
    try:
        requested.mkdir(mode=0o700)
        info = requested.lstat()
    except OSError as error:
        raise CheckError(f"cannot exclusively create artifact directory: {error}") from error
    require(stat.S_ISDIR(info.st_mode), "artifact directory must be a physical directory")
    require(info.st_uid == os.getuid(), "artifact directory must be owned by the current user")
    require(info.st_mode & 0o077 == 0, "artifact directory permissions must exclude group and other access")
    require(requested.resolve(strict=True) == requested, "artifact directory must remain canonical")
    return requested


def _read_bounded_artifact(path: Path) -> bytes:
    try:
        before = path.lstat()
    except OSError as error:
        raise CheckError(f"cannot stat artifact input {path.name}: {error}") from error
    require(stat.S_ISREG(before.st_mode), f"artifact input {path.name} must be a regular file")
    require(before.st_size <= ARTIFACT_FILE_CAP_BYTES, f"artifact input {path.name} exceeds the per-file cap")
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError as error:
        raise CheckError(f"cannot open artifact input {path.name} without following links: {error}") from error
    try:
        opened = os.fstat(fd)
        require(
            stat.S_ISREG(opened.st_mode) and (opened.st_dev, opened.st_ino) == (before.st_dev, before.st_ino),
            f"artifact input {path.name} changed identity before reading",
        )
        chunks: list[bytes] = []
        total = 0
        while total <= ARTIFACT_FILE_CAP_BYTES:
            chunk = os.read(fd, min(64 * 1024, ARTIFACT_FILE_CAP_BYTES + 1 - total))
            if not chunk:
                break
            chunks.append(chunk)
            total += len(chunk)
        after = os.fstat(fd)
        require(total <= ARTIFACT_FILE_CAP_BYTES, f"artifact input {path.name} exceeds the per-file cap")
        require(total == opened.st_size == after.st_size, f"artifact input {path.name} changed size while reading")
        require((opened.st_dev, opened.st_ino, opened.st_mtime_ns) == (after.st_dev, after.st_ino, after.st_mtime_ns),
                f"artifact input {path.name} changed while reading")
        return b"".join(chunks)
    finally:
        os.close(fd)


class _ArtifactRetention:
    def __init__(self, root: Path) -> None:
        self.root = root
        self.total_bytes = 0
        self.completed: set[str] = set()

    def retain_fixture(
        self, name: str, pin_stdout: bytes, fixture_path: Path, candidate_path: Path
    ) -> None:
        require(name in RETURN_WHILE_ARTIFACT_FIXTURE_NAMES, "artifact name is outside the fixed Return/While artifact roster")
        require(name not in self.completed, f"duplicate artifact fixture: {name}")
        payloads = (
            (f"{name}.pin.stdout.json", pin_stdout),
            (f"{name}.source-span-pin.json", _read_bounded_artifact(fixture_path)),
            (f"{name}.candidate.json", _read_bounded_artifact(candidate_path)),
        )
        for filename, payload in payloads:
            require(len(payload) <= ARTIFACT_FILE_CAP_BYTES, f"artifact {filename} exceeds the per-file cap")
            require(self.total_bytes + len(payload) <= ARTIFACT_TOTAL_CAP_BYTES, "artifact capture exceeds the total byte cap")
            destination = self.root / filename
            flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
            try:
                fd = os.open(destination, flags, 0o600)
                with os.fdopen(fd, "wb") as stream:
                    written = stream.write(payload)
                    stream.flush()
                    info = os.fstat(stream.fileno())
            except OSError as error:
                raise CheckError(f"cannot exclusively retain artifact {filename}: {error}") from error
            require(written == len(payload), f"artifact {filename} was only partially written")
            require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid(), f"artifact {filename} ownership/type changed")
            require(info.st_size == len(payload) and info.st_mode & 0o077 == 0, f"artifact {filename} size/permissions changed")
            self.total_bytes += len(payload)
        self.completed.add(name)

    def require_complete(self) -> None:
        require(self.completed == set(RETURN_WHILE_ARTIFACT_FIXTURE_NAMES), "artifact capture did not retain the exact eight-fixture roster")


def _load_normalizer() -> Any:
    name = "_adamas_method_while_projection_checker_normalizer"
    module = sys.modules.get(name)
    if module is not None:
        return module
    spec = importlib.util.spec_from_file_location(name, NORMALIZER_PATH)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load the source-span pin normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    try:
        spec.loader.exec_module(module)
    except Exception:
        sys.modules.pop(name, None)
        raise
    return module


def _receiver_brace_cr_comment_controls(normalizer: Any) -> int:
    source_module = normalizer._receiver_brace_control_module()

    def token_view(source: bytes) -> list[tuple[bytes, int, int, int]]:
        return [
            (token.text, token.start, token.end, token.line)
            for token in source_module._lex(source)
        ]

    comment_cases = (
        ("CR comment hides fake controls and preserves UTF-8 byte spans", "π # hidden end if while\r extra\nend".encode("utf-8"), None),
        ("LF comment hides fake controls", b"before # hidden end if while\nend", None),
        ("CRLF comment hides fake controls", b"before # hidden end if while\r\nend", None),
        ("incomplete CR comment hides fake controls through EOF", b"before # hidden\r end if while", [(b"before", 0, 6, 0)]),
        ("outside-comment CRLF remains accepted", b"before\r\nend", None),
    )
    for label, source, explicit_expected in comment_cases:
        if explicit_expected is None:
            end_start = source.rfind(b"end")
            first = (b"\xcf\x80", 0, 2, 0) if source.startswith(b"\xcf\x80") else (b"before", 0, 6, 0)
            expected = [first, (b"end", end_start, end_start + 3, 1)]
        else:
            expected = explicit_expected
        require(
            token_view(source) == expected,
            f"receiver-brace CR-comment control changed byte spans: {label}",
        )

    try:
        source_module._lex(b"before\rend")
    except source_module.ReceiverBraceControlError as error:
        require(
            str(error) == "bare carriage return is outside the receiver-brace byte profile",
            "outside-comment bare CR was refused for an unexpected reason",
        )
    else:
        raise CheckError("outside-comment bare CR must remain rejected")

    for name in ("return_while_direct", "return_while_elsif"):
        source = (FIXTURE_DIRECTORY / f"{name}.cr").read_bytes()
        carriage_return = source.index(b"\r")
        line_feed = source.index(b"\n", carriage_return)
        try:
            tokens = source_module._lex(source)
            facts = source_module.discover_source_facts(source)
        except source_module.ReceiverBraceControlError as error:
            raise CheckError(
                f"{name}: CR inside an LF-terminated comment failed receiver-brace indexing: {error}"
            ) from error
        require(not facts, f"{name}: Return/While source must not invent receiver-brace controls")
        if name == "return_while_direct":
            next_start = source.index(b"    0\n", line_feed + 1) + 4
            expected_text = b"<literal>"
            expected_width = 1
        else:
            next_start = source.index(b"      else\n", line_feed + 1) + 6
            expected_text = b"else"
            expected_width = 4
        following = [token for token in tokens if token.start == next_start]
        require(
            len(following) == 1
            and following[0].text == expected_text
            and following[0].end == next_start + expected_width
            and following[0].line == source[:next_start].count(b"\n"),
            f"{name}: post-comment token byte span or line changed",
        )
    return 8


def _elsif_chain_cr_comment_controls(normalizer: Any) -> int:
    receiver_module = normalizer._receiver_brace_control_module()
    source_index = receiver_module._load_elsif_helper()
    checked = 0

    for name in RETURN_WHILE_FIXTURE_NAMES:
        source = (FIXTURE_DIRECTORY / f"{name}.cr").read_bytes()
        force_index = name == "return_while_direct"
        try:
            tokens = source_index._scan_tokens(source, force_index=force_index)
        except source_index.IfChainWireError as error:
            raise CheckError(f"{name}: If/elsif source-index scan failed: {error}") from error

        if b"elsif" in source:
            marker_start = source.index(b"elsif")
            require(
                any(token.text == b"elsif" and token.start == marker_start
                    and token.end == marker_start + len(b"elsif") for token in tokens),
                f"{name}: authored elsif marker lost its byte span",
            )
        else:
            require(
                not tokens if not force_index else bool(tokens),
                f"{name}: source-index fast path changed for a fixture without elsif",
            )

        if name in {"return_while_direct", "return_while_elsif"}:
            carriage_return = source.index(b"\r")
            comment_start = source.rfind(b"#", 0, carriage_return)
            line_feed = source.index(b"\n", carriage_return)
            require(
                comment_start > source.rfind(b"\n", 0, carriage_return),
                f"{name}: CR control is no longer inside a line comment",
            )
            require(
                not any(comment_start <= token.start < line_feed for token in tokens),
                f"{name}: comment bytes after CR created source-index tokens",
            )
            if name == "return_while_direct":
                next_start = source.index(b"    0\n", line_feed + 1) + 4
                expected_text = b"<literal>"
                expected_width = 1
                require(
                    sum(token.text == b"end" for token in tokens) == 3,
                    "return_while_direct: comment text fabricated a control end",
                )
            else:
                next_start = source.index(b"      else\n", line_feed + 1) + 6
                expected_text = b"else"
                expected_width = 4
                expected_markers = [
                    (b"elsif", source.index(b"elsif"), source.index(b"elsif") + 5),
                    (b"else", next_start, next_start + 4),
                ]
                observed_markers = [
                    (token.text, token.start, token.end)
                    for token in tokens if token.text in {b"elsif", b"else"}
                ]
                require(
                    observed_markers == expected_markers,
                    "return_while_elsif: authored branch marker byte spans changed",
                )
                require(
                    sum(token.text == b"end" for token in tokens) == 4,
                    "return_while_elsif: comment text fabricated a control end",
                )
            following = [token for token in tokens if token.start == next_start]
            require(
                len(following) == 1
                and following[0].text == expected_text
                and following[0].end == next_start + expected_width,
                f"{name}: token after CR comment has a changed byte span",
            )
        checked += 1

    comment_cases = (
        ("CR comment", b"def f\n  # fake elsif\r end else\n  1\nend\n", True),
        ("CRLF comment", b"def f\n  # fake elsif\r\n  1\nend\n", True),
        ("LF comment", b"def f\n  # fake elsif end\n  1\nend\n", True),
        ("incomplete comment", b"def f\n  # fake elsif\r end", False),
    )
    for label, source, has_following_statement in comment_cases:
        tokens = source_index._scan_tokens(source, force_index=True)
        comment_start = source.index(b"#")
        line_feed = source.find(b"\n", comment_start)
        comment_end = len(source) if line_feed < 0 else line_feed
        require(
            not any(comment_start <= token.start < comment_end for token in tokens),
            f"If/elsif {label} exposed comment words as tokens",
        )
        if has_following_statement:
            next_start = source.index(b"  1\n", comment_end + 1) + 2
            following = [token for token in tokens if token.start == next_start]
            require(
                len(following) == 1 and following[0].text == b"<literal>"
                and following[0].end == next_start + 1,
                f"If/elsif {label} changed the following statement span",
            )
        else:
            require(
                not any(token.start >= comment_start for token in tokens),
                "If/elsif incomplete comment did not consume through EOF",
            )
        checked += 1

    crlf_source = b"def f\r\n  1\r\nend\n"
    crlf_tokens = source_index._scan_tokens(crlf_source, force_index=True)
    end_start = crlf_source.rindex(b"end")
    require(
        any(token.text == b"end" and token.start == end_start and token.end == end_start + 3
            for token in crlf_tokens),
        "If/elsif outside-comment CRLF control changed",
    )
    checked += 1

    try:
        source_index._scan_tokens(b"def f\r  1\n", force_index=True)
    except source_index.IfChainWireError as error:
        require(
            str(error) == "bare carriage return is outside the elsif source-index profile",
            "outside-comment bare CR was refused for an unexpected reason",
        )
    else:
        raise CheckError("outside-comment bare CR must remain rejected by If/elsif indexing")
    checked += 1
    return checked


def _return_while_source_frame_controls(
    normalizer: Any,
    fixture_name: str,
    source: bytes,
    root: dict[str, Any],
) -> int:
    """Check exact source-paired While spans and the narrow null-end exception."""
    receiver_module = normalizer._receiver_brace_control_module()
    source_index = receiver_module._load_elsif_helper()

    def control_maps(source_bytes: bytes):
        tokens = source_index._scan_tokens(source_bytes, force_index=True)
        controls, def_ends, frames = source_index._build_source_controls(tokens)
        maps = source_index._source_maps(tokens, controls, frames, def_ends)
        return tokens, maps

    def matched(node: dict[str, Any], kind: bytes, source_bytes: bytes, tokens: Any, maps: Any):
        row = source_index._projector_node_row(
            node, source_bytes, f"Return/While {kind.decode('ascii')} source-frame control",
        )
        return source_index._matched_frame(row, kind, len(source_bytes), tokens, maps)

    checked = 0
    if fixture_name == "return_while_nested":
        tokens, maps = control_maps(source)
        loops = sorted(
            (node for node in _walk_candidate(root) if node.get("kind") == "While"),
            key=lambda node: tuple(node.get("span", [])),
        )
        require(len(loops) == 2, "nested Return/While source must retain its outer and inner While")
        outer, inner = loops
        frames = []
        for label, node in (("outer", outer), ("inner", inner)):
            require(node.get("end_span") is None, f"nested {label} While no longer uses null end metadata")
            frame = matched(node, b"while", source, tokens, maps)
            require(frame is not None and frame.end_index is not None,
                    f"nested {label} While has no source-matched closing frame")
            opening = tokens[frame.opener_index]
            closing = tokens[frame.end_index]
            require(
                node.get("span") == [opening.start, closing.end]
                and source[opening.start:opening.end] == b"while"
                and source[closing.start:closing.end] == b"end",
                f"nested {label} While full span differs from its exact source frame",
            )
            frames.append((frame, opening, closing))
            checked += 1

        outer_frame, _outer_opening, outer_closing = frames[0]
        _inner_frame, _inner_opening, inner_closing = frames[1]

        explicit_null = copy.deepcopy(outer)
        explicit_null["end_span"] = None
        require(
            matched(explicit_null, b"while", source, tokens, maps) is not None,
            "explicit-null While end metadata lost its exact source-derived frame",
        )
        checked += 1

        explicit_exact = copy.deepcopy(outer)
        explicit_exact["end_span"] = [outer_closing.start, outer_closing.end]
        require(
            matched(explicit_exact, b"while", source, tokens, maps) is not None,
            "exact explicit While end metadata was refused",
        )
        checked += 1

        shifted_opening = copy.deepcopy(outer)
        shifted_opening["span"] = [outer["span"][0] + 1, outer["span"][1]]
        require(
            matched(shifted_opening, b"while", source, tokens, maps) is None,
            "source-paired While accepted a shifted opener",
        )
        checked += 1

        shifted_end = copy.deepcopy(outer)
        shifted_end["span"] = [outer["span"][0], outer["span"][1] - 1]
        require(
            matched(shifted_end, b"while", source, tokens, maps) is None,
            "source-paired While accepted a shifted closing boundary",
        )
        checked += 1

        shortened_outer = copy.deepcopy(outer)
        shortened_outer["span"] = [outer["span"][0], inner_closing.end]
        require(
            matched(shortened_outer, b"while", source, tokens, maps) is None,
            "outer While borrowed the nested While's closing end",
        )
        checked += 1

        wrong_explicit_end = copy.deepcopy(outer)
        wrong_explicit_end["end_span"] = [inner_closing.start, inner_closing.end]
        require(
            matched(wrong_explicit_end, b"while", source, tokens, maps) is None,
            "While accepted non-null end metadata from a nested frame",
        )
        checked += 1

        if_node = _find_one(list(_walk_candidate(root)), "If", "nested Return/While source")
        require(matched(if_node, b"if", source, tokens, maps) is not None,
                "nested If source control lost its exact frame")
        missing_if_end = copy.deepcopy(if_node)
        missing_if_end.pop("end_span", None)
        require(
            matched(missing_if_end, b"if", source, tokens, maps) is None,
            "If without end metadata was admitted by the While exception",
        )
        checked += 1
        null_if_end = copy.deepcopy(if_node)
        null_if_end["end_span"] = None
        require(
            matched(null_if_end, b"if", source, tokens, maps) is None,
            "If with null end metadata was admitted by the While exception",
        )
        checked += 1

        unless_source = b"unless condition\n  1\nend\n"
        unless_tokens, unless_maps = control_maps(unless_source)
        opener_index = unless_maps.token_index_by_start.get(0)
        require(opener_index is not None, "Unless metadata control has no source opener")
        unless_frame = unless_maps.frame_by_opener_kind.get((opener_index, b"unless"))
        require(unless_frame is not None and unless_frame.end_index is not None,
                "Unless metadata control has no exact source closing frame")
        unless_close = unless_tokens[unless_frame.end_index]
        unless_node = {
            "ref": 0,
            "kind": "Unless",
            "span": [0, unless_close.end],
            "path_is_absolute": False,
            "is_struct": False,
            "is_abstract": False,
            "children": [],
            "end_span": [unless_close.start, unless_close.end],
        }
        require(
            matched(unless_node, b"unless", unless_source, unless_tokens, unless_maps) is not None,
            "exact Unless end metadata was refused",
        )
        checked += 1
        missing_unless_end = copy.deepcopy(unless_node)
        missing_unless_end.pop("end_span", None)
        require(
            matched(missing_unless_end, b"unless", unless_source, unless_tokens, unless_maps) is None,
            "Unless without end metadata was admitted by the While exception",
        )
        checked += 1
        null_unless_end = copy.deepcopy(unless_node)
        null_unless_end["end_span"] = None
        require(
            matched(null_unless_end, b"unless", unless_source, unless_tokens, unless_maps) is None,
            "Unless with null end metadata was admitted by the While exception",
        )
        checked += 1
        return checked

    if fixture_name == "return_while_elsif":
        plan = source_index.validate_elsif_chain_tree(source, root)
        require(len(plan.members) == 2,
                "authentic return_while_elsif source must retain both source-owned If members")
        loops = [node for node in _walk_candidate(root) if node.get("kind") == "While"]
        require(len(loops) == 1 and loops[0].get("end_span") is None,
                "return_while_elsif must retain one While with canonical null end metadata")
        checked += 1

        condition_mutant = copy.deepcopy(root)
        mutant_while = _find_one(list(_walk_candidate(condition_mutant)), "While", "condition-slot control")
        children = mutant_while.get("children")
        require(isinstance(children, list) and len(children) == 2,
                "return_while_elsif While child slots changed")
        children[0], children[1] = children[1], children[0]
        try:
            source_index.validate_elsif_chain_tree(source, condition_mutant)
        except source_index.IfChainWireError as error:
            require(
                "source-authenticated chain root does not reach a valid MethodBody statement owner" in str(error),
                f"While condition-slot refusal changed reason: {error}",
            )
        else:
            raise CheckError("If-chain under a While condition slot was accepted as a method statement")
        checked += 1
        return checked

    raise CheckError(f"unexpected source-frame control fixture: {fixture_name}")


def _walk_candidate(node: Any):
    if isinstance(node, dict):
        yield node
        for child in node.get("children", []):
            if isinstance(child, dict):
                yield from _walk_candidate(child)


def _walk_ast(node: Any):
    if isinstance(node, dict):
        yield node
        for child in node.get("children", []):
            if isinstance(child, dict):
                yield from _walk_ast(child.get("node"))


def _find_one(nodes: list[dict[str, Any]], kind: str, label: str) -> dict[str, Any]:
    matches = [node for node in nodes if node.get("kind") == kind]
    if not matches:
        raise CheckError(f"{label} has no {kind} node")
    return matches[0]


def _load_fixture(path: Path) -> dict[str, Any]:
    try:
        fixture = json.loads(path.read_text())
    except (OSError, json.JSONDecodeError) as error:
        raise CheckError(f"cannot load frozen fixture {path.name}: {error}") from error
    if not isinstance(fixture, dict):
        raise CheckError(f"fixture {path.name} is not an object")
    return fixture


def _crystal_env(tmp_root: Path) -> dict[str, str]:
    if not CRYSTAL_BIN.is_file() or not os.access(CRYSTAL_BIN, os.X_OK):
        raise CheckError(f"pinned Crystal executable is unavailable: {CRYSTAL_BIN}")
    pinned_src = CRYSTAL_ROOT / "src"
    pinned_lib = CRYSTAL_ROOT / "lib"
    if not pinned_src.is_dir() or not pinned_lib.is_dir():
        raise CheckError(f"pinned Crystal source libraries are unavailable: {pinned_lib}, {pinned_src}")
    cache = tmp_root / "method-while-crystal-cache"
    cache.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env["TMPDIR"] = str(tmp_root)
    env["CRYSTAL_CACHE_DIR"] = str(cache)
    env["CRYSTAL_PATH"] = os.pathsep.join((str(ROOT / "src"), str(pinned_lib), str(pinned_src)))
    env["SDKROOT"] = "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    env["DEVELOPER_DIR"] = "/Library/Developer/CommandLineTools"
    return env


def _emit_wire(
    fixture_path: Path,
    output_path: Path,
    *,
    env: dict[str, str],
    ast_schema: str = AST_SCHEMA,
) -> tuple[dict[str, Any], str]:
    completed = subprocess.run(
        [str(CRYSTAL_BIN), "run", str(WIRE_PATH), "--", str(fixture_path), str(output_path), ast_schema],
        cwd=ROOT,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=120,
        check=False,
    )
    if completed.returncode != 0:
        raise CheckError(
            f"pinned candidate wire failed for {fixture_path.name}: "
            f"exit={completed.returncode}; stderr={completed.stderr[-2000:]}"
        )
    try:
        wire = json.loads(output_path.read_text())
    except (OSError, json.JSONDecodeError) as error:
        raise CheckError(f"candidate wire output is invalid for {fixture_path.name}: {error}") from error
    require(isinstance(wire, dict), "candidate wire root must be an object")
    return wire, completed.stdout.strip()


def _emit_pin_ast(
    source_path: Path, *, env: dict[str, str], retain_stdout: bool = False
) -> tuple[dict[str, Any], bytes]:
    completed = subprocess.run(
        [str(CRYSTAL_BIN), "run", str(PIN_AST_PATH), "--", str(source_path)],
        cwd=ROOT,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=not retain_stdout,
        timeout=120,
        check=False,
    )
    if completed.returncode != 0:
        stderr_tail = completed.stderr[-2000:]
        stderr_text = stderr_tail.decode("utf-8", "replace") if isinstance(stderr_tail, bytes) else stderr_tail
        raise CheckError(
            f"pinned Crystal full-file AST emitter failed for {source_path.name}: "
            f"exit={completed.returncode}; stderr={stderr_text}"
        )
    pin_stdout = completed.stdout if isinstance(completed.stdout, bytes) else completed.stdout.encode("utf-8")
    try:
        document = json.loads(completed.stdout)
    except json.JSONDecodeError as error:
        raise CheckError(f"pinned AST output is invalid for {source_path.name}: {error}") from error
    require(isinstance(document, dict), "pinned AST root must be an object")
    require(document.get("profile") == "source-span-full-file-pin-ast-v1", "unexpected Pin AST profile")
    require(document.get("schema") == 1, "unsupported Pin AST schema")
    require(document.get("pin", {}).get("version") == "1.21.1", "Pin compiler version changed")
    require(
        document.get("pin", {}).get("commit") == "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef",
        "Pin parser commit changed",
    )
    require(document.get("pin", {}).get("parse_mode") == "Normal", "Pin parse mode changed")
    require(document.get("pin", {}).get("eof_checked") is True, "Pin emitter did not check EOF")
    source_bytes = source_path.read_bytes()
    require(document.get("source_sha256") == hashlib.sha256(source_bytes).hexdigest(), "Pin source digest mismatch")
    require(document.get("source_bytes") == len(source_bytes), "Pin source byte count mismatch")
    require(type(document.get("node_count")) is int, "Pin node count is missing")
    require(isinstance(document.get("ast"), dict), "Pin AST is missing")
    return document, pin_stdout


def _pin_return_counts(node: Any, under_while: bool = False) -> tuple[int, int]:
    if not isinstance(node, dict):
        return 0, 0
    kind = node.get("kind")
    inside = under_while or kind == "Crystal::While"
    total = 1 if kind == "Crystal::Return" else 0
    owned = 1 if inside and kind == "Crystal::Return" else 0
    for child in node.get("children", []):
        if isinstance(child, dict):
            nested_total, nested_owned = _pin_return_counts(child.get("node"), inside)
            total += nested_total
            owned += nested_owned
    return total, owned


def _return_while_elsif_opener_controls(
    normalizer: Any, source: bytes, root: dict[str, Any],
) -> int:
    """Keep the newly admitted opener bound to this root's exact chain facts."""
    chain_module = normalizer._elsif_chain_projection_module()
    projection = normalizer._return_while_projection_module()
    facts = chain_module.build_elsif_chain_projection_plan(source, root)
    require(len(facts) == 2, "return_while_elsif must retain two authenticated chain facts")
    expected = (
        "Return under While is outside an exact ordinary nominal method statement-body route"
    )
    checked = 0

    try:
        projection.build_return_while_projection_plan(source, root)
    except projection.ReturnWhileProjectionError as error:
        require(str(error) == expected, f"elsif without chain facts refused at wrong seam: {error}")
    else:
        raise CheckError("Return/While route accepted an elsif opener without chain facts")
    checked += 1

    authorized = projection.build_return_while_projection_plan(
        source, root, chain_plan=facts,
    )
    returns = [node for node in _walk_candidate(root) if node.get("kind") == "Return"]
    require(
        authorized.matches(source, root)
        and len(returns) == 2
        and len(authorized.granted_returns) == 2
        and all(authorized.allows(node) for node in returns),
        "exact chain facts did not authorize both full-root Return routes",
    )
    checked += 1

    elsif_nodes = [
        node for node in _walk_candidate(root)
        if node.get("kind") == "If"
        and isinstance(node.get("span"), list)
        and source[node["span"][0]:node["span"][0] + 5] == b"elsif"
    ]
    require(len(elsif_nodes) == 1, "authentic return_while_elsif candidate must retain one elsif If")
    elsif_identity = id(elsif_nodes[0])
    original_fact = facts[elsif_identity]
    for label, altered in (
        ("index", replace(original_fact, node_index=original_fact.node_index + 1)),
        ("span", replace(original_fact, start_byte=original_fact.start_byte + 1)),
    ):
        wrong = dict(facts)
        wrong[elsif_identity] = altered
        try:
            projection.build_return_while_projection_plan(source, root, chain_plan=wrong)
        except projection.ReturnWhileProjectionError as error:
            require(str(error) == expected, f"wrong elsif fact {label} refused at wrong seam: {error}")
        else:
            raise CheckError(f"Return/While route accepted a wrong elsif fact {label}")
        checked += 1

    missing = dict(facts)
    del missing[elsif_identity]
    try:
        projection.build_return_while_projection_plan(source, root, chain_plan=missing)
    except projection.ReturnWhileProjectionError as error:
        require(str(error) == expected, f"removed elsif fact refused at wrong seam: {error}")
    else:
        raise CheckError("Return/While route accepted a removed elsif chain fact")
    checked += 1
    return checked


def _return_while_plan(
    normalizer: Any, source: bytes, root: dict[str, Any], *, mode: str,
) -> Any:
    projection = normalizer._return_while_projection_module()
    require(
        projection.SELECTOR == RETURN_WHILE_MODE
        and projection.RETURN_WHILE_INDEX_READ_SELECTOR == RETURN_WHILE_INDEX_READ_MODE,
        "Return/While helper selectors differ from the checker’s sealed modes",
    )
    chain_module = normalizer._elsif_chain_projection_module()
    validation_module = chain_module._validation_module()
    chain_plan = None
    if validation_module.source_has_elsif_chain(source):
        chain_plan = chain_module.build_elsif_chain_projection_plan(source, root)
    return projection.build_return_while_projection_plan(
        source, root, chain_plan=chain_plan, mode=mode,
    )


def _index_read_nodes(root: dict[str, Any]) -> list[dict[str, Any]]:
    return [
        node for node in _walk_candidate(root)
        if node.get("kind") == "Call"
        and node.get("call_form") in {"IndexRead", "IndexReadSafe"}
    ]


def _expect_projection_failure(normalizer: Any, label: str, callback: Any) -> None:
    try:
        callback()
    except normalizer.ProjectionError:
        return
    raise CheckError(f"new Return/While IndexRead guard accepted synthetic {label} mutation")


def _replace_node_with_wrapper(
    root: dict[str, Any], target: dict[str, Any], wrapper_kind: str,
) -> None:
    refs = [node.get("ref", -1) for node in _walk_candidate(root)]
    next_ref = max((value for value in refs if type(value) is int), default=-1) + 1
    wrapper = {
        "ref": next_ref,
        "kind": wrapper_kind,
        "span": list(target["span"]),
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": [target],
    }

    def replace(parent: dict[str, Any]) -> bool:
        children = parent.get("children")
        if not isinstance(children, list):
            return False
        for index, child in enumerate(children):
            if child is target:
                children[index] = wrapper
                return True
            if isinstance(child, dict) and replace(child):
                return True
        return False

    require(replace(root), f"synthetic {wrapper_kind} control could not find its IndexRead child")


def _return_while_index_read_plan_controls(
    normalizer: Any, source: bytes, root: dict[str, Any],
) -> int:
    """Exercise exact mode/root/read identity and closed owner-route boundaries."""
    projection = normalizer._return_while_projection_module()
    chain_module = normalizer._elsif_chain_projection_module()
    reads = [node for node in _index_read_nodes(root) if node.get("call_form") == "IndexRead"]
    require(len(reads) == 4, "lexical witness must retain its four source-owned ordinary reads")
    plan = _return_while_plan(normalizer, source, root, mode=RETURN_WHILE_INDEX_READ_MODE)
    require(plan.mode == RETURN_WHILE_INDEX_READ_MODE, "new index-read mode identity changed")
    require(
        isinstance(plan.granted_index_reads, frozenset)
        and plan.granted_index_reads == frozenset(id(node) for node in reads),
        "new mode did not grant exactly the source-root-bound witness reads",
    )
    require(plan.matches(source, root), "index-read plan refused its exact source root")
    require(
        all(plan.authenticates_index_read(source, root, node) for node in reads),
        "new mode did not authenticate each exact ordinary witness read",
    )
    checked = 3

    legacy = _return_while_plan(normalizer, source, root, mode=RETURN_WHILE_MODE)
    require(legacy.mode == RETURN_WHILE_MODE, "legacy Return/While mode identity changed")
    require(
        isinstance(legacy.granted_index_reads, frozenset)
        and not legacy.granted_index_reads
        and not any(legacy.authenticates_index_read(source, root, node) for node in reads),
        "legacy Return/While mode acquired IndexRead authority",
    )
    checked += 1

    projector = normalizer.SourceSpanProjector(
        source,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
        return_while_mode=RETURN_WHILE_INDEX_READ_MODE,
    )
    _expect_projection_failure(
        normalizer,
        "no-plan", lambda: projector.project(root),
    )
    _expect_projection_failure(
        normalizer,
        "legacy-plan/new-mode", lambda: projector.project(root, return_while_plan=legacy),
    )
    checked += 2

    for label, wrong_source, wrong_root, wrong_read in (
        ("wrong-source", source + b" ", root, reads[0]),
        ("equal-root-clone", source, copy.deepcopy(root), None),
    ):
        if wrong_read is None:
            wrong_read = next(
                node for node in _index_read_nodes(wrong_root)
                if node.get("call_form") == "IndexRead"
            )
        require(
            not plan.matches(wrong_source, wrong_root)
            and not plan.authenticates_index_read(wrong_source, wrong_root, wrong_read),
            f"index-read plan crossed its {label} binding",
        )
        checked += 1

    original_ref = root.get("ref")
    require(type(original_ref) is int, "bound complete root must have an integer ref")
    try:
        root["ref"] = original_ref + 1
        require(
            not plan.matches(source, root)
            and not plan.authenticates_index_read(source, root, reads[0]),
            "index-read plan accepted an in-place mutation of its bound complete root",
        )
    finally:
        root["ref"] = original_ref
    require(
        plan.matches(source, root)
        and all(plan.authenticates_index_read(source, root, node) for node in reads),
        "index-read plan did not recover after restoring the bound complete root",
    )
    copied_read = copy.deepcopy(reads[0])
    require(
        not plan.authenticates_index_read(source, root, copied_read),
        "index-read plan accepted a deep-copied read node",
    )
    checked += 2

    def reject_mutant(label: str, mutate: Any) -> None:
        mutant_root = copy.deepcopy(root)
        mutant_read = next(
            node for node in _index_read_nodes(mutant_root)
            if node.get("call_form") == "IndexRead"
        )
        mutate(mutant_read)
        try:
            mutant_plan = _return_while_plan(
                normalizer, source, mutant_root, mode=RETURN_WHILE_INDEX_READ_MODE,
            )
        except (
            normalizer.ProjectionError,
            projection.ReturnWhileProjectionError,
            chain_module.IfChainProjectionError,
        ):
            return
        mutant_projector = normalizer.SourceSpanProjector(
            source,
            def_field_schema=DEF_SCHEMA,
            ast_field_schema=AST_SCHEMA,
            return_while_mode=RETURN_WHILE_INDEX_READ_MODE,
        )
        try:
            mutant_projector.project(mutant_root, return_while_plan=mutant_plan)
        except normalizer.ProjectionError:
            return
        raise CheckError(f"new mode accepted forged {label} geometry")

    reject_mutant("shifted opening bracket", lambda node: node["span"].__setitem__(0, node["span"][0] + 1))
    reject_mutant("shifted closing bracket", lambda node: node["span"].__setitem__(1, node["span"][1] - 1))
    reject_mutant("forged name location", lambda node: node["name_span"].__setitem__(0, node["name_span"][0] + 1))
    checked += 3

    for boundary_kind in ("CallWithBlock", "Block", "Proc", "FunctionDef", "MethodBody"):
        boundary_root = copy.deepcopy(root)
        boundary_read = next(
            node for node in _index_read_nodes(boundary_root)
            if node.get("call_form") == "IndexRead"
        )
        _replace_node_with_wrapper(boundary_root, boundary_read, boundary_kind)
        boundary_plan = _return_while_plan(
            normalizer, source, boundary_root, mode=RETURN_WHILE_INDEX_READ_MODE,
        )
        boundary_returns = [
            node for node in _walk_candidate(boundary_root)
            if node.get("kind") == "Return"
        ]
        require(
            len(boundary_returns) == 1
            and boundary_plan.allows(boundary_returns[0])
            and not boundary_plan.authenticates_index_read(source, boundary_root, boundary_read),
            f"new mode crossed the synthetic {boundary_kind} owner boundary or lost the valid Return",
        )
        checked += 1

    return checked


def _return_while_index_read_selector_controls(
    normalizer: Any, candidate_path: Path, fixture_path: Path,
) -> int:
    expected_tuple = (
        "source-span", DEF_SCHEMA, AST_SCHEMA, RETURN_WHILE_INDEX_READ_MODE,
    )
    require(expected_tuple == RETURN_WHILE_INDEX_READ_SCHEMA_TUPLE,
            "sealed Return/While IndexRead schema tuple changed")
    expected_legacy = ("source-span", DEF_SCHEMA, AST_SCHEMA, RETURN_WHILE_MODE)
    require(expected_legacy == RETURN_WHILE_LEGACY_SCHEMA_TUPLE,
            "legacy Return/While schema tuple changed")
    checked = 0
    for selector, value in (
        ("index_read_schema", "index-read-v1"),
        ("index_write_schema", "index-write-v1"),
    ):
        try:
            normalizer.compare_files(
                candidate_path,
                fixture_path,
                profile=expected_tuple[0],
                def_field_schema=expected_tuple[1],
                ast_field_schema=expected_tuple[2],
                return_while_mode=expected_tuple[3],
                **{selector: value},
            )
        except normalizer.ProjectionError:
            checked += 1
        else:
            raise CheckError(f"sealed Return/While IndexRead mode accepted extra selector {selector}")
    return checked


def _return_while_ungranted_index_read_fixture(
    normalizer: Any,
    temp_root: Path,
    env: dict[str, str],
    artifacts: _ArtifactRetention | None,
) -> int:
    name = RETURN_WHILE_INDEX_READ_NEGATIVE_NAME
    source_path = FIXTURE_DIRECTORY / f"{name}.cr"
    source_bytes = source_path.read_bytes()
    pin_document, pin_stdout = _emit_pin_ast(
        source_path, env=env, retain_stdout=artifacts is not None,
    )
    require(pin_document.get("source_sha256") == hashlib.sha256(source_bytes).hexdigest(),
            "ungranted IndexRead Pin source digest changed")
    total_returns, loop_returns = _pin_return_counts(pin_document["ast"])
    require(total_returns == loop_returns == 1,
            "ungranted IndexRead control must retain one valid Return under its While")
    pin = dict(pin_document["pin"])
    pin.update({
        "ast": pin_document["ast"],
        "node_count": pin_document["node_count"],
        "root_kind": pin_document["root_kind"],
    })
    fixture = {
        "schema": 1,
        "profile": "source-span",
        "source": source_bytes.decode("utf-8"),
        "source_sha256": hashlib.sha256(source_bytes).hexdigest(),
        "pin": pin,
    }
    fixture_path = temp_root / f"{name}.source-span-pin.json"
    fixture_path.write_text(json.dumps(fixture, ensure_ascii=False, separators=(",", ":")))
    candidate_path = temp_root / f"{name}.candidate.json"
    wire, _signal = _emit_wire(fixture_path, candidate_path, env=env)
    rows = wire.get("cases")
    require(isinstance(rows, list) and len(rows) == 1, "ungranted IndexRead wire must contain one source row")
    row = rows[0]
    tree = row.get("tree") if isinstance(row, dict) else None
    root = tree.get("root") if isinstance(tree, dict) else None
    require(isinstance(root, dict), "ungranted IndexRead candidate root is missing")
    reads = _index_read_nodes(root)
    ordinary = [node for node in reads if node.get("call_form") == "IndexRead"]
    safe = [node for node in reads if node.get("call_form") == "IndexReadSafe"]
    require(len(ordinary) == len(safe) == 1,
            "ungranted fixture must retain one ordinary outside read and one safe While read")
    plan = _return_while_plan(
        normalizer, source_bytes, root, mode=RETURN_WHILE_INDEX_READ_MODE,
    )
    returns = [node for node in _walk_candidate(root) if node.get("kind") == "Return"]
    require(
        len(returns) == 1 and plan.allows(returns[0])
        and not plan.authenticates_index_read(source_bytes, root, ordinary[0])
        and not plan.authenticates_index_read(source_bytes, root, safe[0]),
        "new plan must retain the valid loop Return and refuse both ungranted read forms",
    )
    if artifacts is not None:
        artifacts.retain_fixture(name, pin_stdout, fixture_path, candidate_path)
    try:
        normalizer.compare_files(
            candidate_path,
            fixture_path,
            profile=RETURN_WHILE_INDEX_READ_SCHEMA_TUPLE[0],
            def_field_schema=RETURN_WHILE_INDEX_READ_SCHEMA_TUPLE[1],
            ast_field_schema=RETURN_WHILE_INDEX_READ_SCHEMA_TUPLE[2],
            return_while_mode=RETURN_WHILE_INDEX_READ_SCHEMA_TUPLE[3],
        )
    except normalizer.ProjectionError as error:
        require(
            str(error) == "IndexRead is not granted by this exact Return/While source root",
            f"ungranted IndexRead refusal changed to an unrelated projection error: {error}",
        )
        print("PASS full-root IndexRead refusal: outside ordinary read and IndexReadSafe remain ungranted")
    else:
        raise CheckError("new Return/While IndexRead mode projected an outside or safe read")
    return 1


def _return_while_full_ast_comparisons(
    normalizer: Any,
    temp_root: Path,
    env: dict[str, str],
    artifacts: _ArtifactRetention | None,
) -> tuple[int, int]:
    witness_source = LEX_SCAN_SOURCE_PATH.read_bytes()
    require(
        hashlib.sha256(witness_source).hexdigest() == LEX_SCAN_SOURCE_SHA256,
        "lex_scan_candidate source identity changed; refresh the source-owned witness",
    )
    method = witness_source[LEX_SCAN_METHOD_START:LEX_SCAN_METHOD_END]
    require(
        hashlib.sha256(method).hexdigest() == LEX_SCAN_METHOD_SHA256,
        "lex_scan_candidate malformed_finish_byte extraction changed",
    )
    require(method.startswith(b"    def self.malformed_finish_byte("), "witness extraction is not the expected method")
    require(b"elsif bytes[cursor] == 0x27_u8\n          return cursor + 1" in method, "witness Return is not in the elsif arm")
    witness_fixture = FIXTURE_DIRECTORY / "return_while_lex_scan_witness.cr"
    expected_witness = LEX_SCAN_WRAPPER_PREFIX + method + LEX_SCAN_WRAPPER_SUFFIX
    require(witness_fixture.read_bytes() == expected_witness, "lex_scan witness fixture differs from exact source extraction")

    projected_nodes = 0
    return_nodes = 0
    while_frame_control_count = 0
    elsif_opener_control_count = 0
    legacy_success_count = 0
    selector_control_count = 0
    index_read_control_count = 0
    for name in RETURN_WHILE_INDEX_READ_POSITIVE_NAMES:
        source_path = FIXTURE_DIRECTORY / f"{name}.cr"
        source_bytes = source_path.read_bytes()
        try:
            source = source_bytes.decode("utf-8")
        except UnicodeDecodeError as error:
            raise CheckError(f"Return/While fixture {name} is not UTF-8: {error}") from error
        pin_document, pin_stdout = _emit_pin_ast(
            source_path, env=env, retain_stdout=artifacts is not None
        )
        require(
            pin_document.get("source_sha256") == hashlib.sha256(source_bytes).hexdigest(),
            f"Pin AST source identity mismatch for {name}",
        )
        total_returns, loop_returns = _pin_return_counts(pin_document["ast"])
        expected_returns = RETURN_WHILE_INDEX_READ_EXPECTED_RETURNS[name]
        require(total_returns == expected_returns, f"Pin Return count changed for {name}: {total_returns}")
        require(loop_returns == expected_returns, f"Pin Return escaped While ownership in {name}")
        pin = dict(pin_document["pin"])
        pin.update({
            "ast": pin_document["ast"],
            "node_count": pin_document["node_count"],
            "root_kind": pin_document["root_kind"],
        })
        fixture = {
            "schema": 1,
            "profile": "source-span",
            "source": source,
            "source_sha256": hashlib.sha256(source_bytes).hexdigest(),
            "pin": pin,
        }
        fixture_path = temp_root / f"{name}.source-span-pin.json"
        fixture_path.write_text(json.dumps(fixture, ensure_ascii=False, separators=(",", ":")))
        candidate_path = temp_root / f"{name}.candidate.json"
        wire, signal = _emit_wire(fixture_path, candidate_path, env=env)
        candidate_root = wire["cases"][0]["tree"]["root"]
        read_counts = (
            sum(node.get("call_form") == "IndexRead" for node in _index_read_nodes(candidate_root)),
            sum(node.get("call_form") == "IndexReadSafe" for node in _index_read_nodes(candidate_root)),
        )
        require(
            read_counts == RETURN_WHILE_INDEX_READ_EXPECTED_COUNTS[name],
            f"IndexRead/IndexReadSafe fixture expectation changed for {name}: {read_counts}",
        )
        if artifacts is not None:
            artifacts.retain_fixture(name, pin_stdout, fixture_path, candidate_path)
        result = normalizer.compare_files(
            candidate_path,
            fixture_path,
            profile=RETURN_WHILE_INDEX_READ_SCHEMA_TUPLE[0],
            def_field_schema=RETURN_WHILE_INDEX_READ_SCHEMA_TUPLE[1],
            ast_field_schema=RETURN_WHILE_INDEX_READ_SCHEMA_TUPLE[2],
            return_while_mode=RETURN_WHILE_INDEX_READ_SCHEMA_TUPLE[3],
        )
        candidate_returns = sum(1 for node in _walk_candidate(candidate_root) if node.get("kind") == "Return")
        require(candidate_returns == expected_returns, f"candidate Return count changed for {name}: {candidate_returns}")
        projected_nodes += result["projected_node_count"]
        return_nodes += candidate_returns
        print(f"PASS Return/While IndexRead full-root Pin {name}: {result['projected_node_count']} nodes; {signal}")

        if name in {"return_while_direct", "return_while_nested", "return_while_elsif", "return_while_nonfinal_method"}:
            legacy = normalizer.compare_files(
                candidate_path,
                fixture_path,
                profile=RETURN_WHILE_LEGACY_SCHEMA_TUPLE[0],
                def_field_schema=RETURN_WHILE_LEGACY_SCHEMA_TUPLE[1],
                ast_field_schema=RETURN_WHILE_LEGACY_SCHEMA_TUPLE[2],
                return_while_mode=RETURN_WHILE_LEGACY_SCHEMA_TUPLE[3],
            )
            require(legacy.get("projected_node_count") == result["projected_node_count"],
                    f"legacy Return/While projected a different complete root for {name}")
            legacy_success_count += 1
        elif name == "return_while_lex_scan_witness":
            try:
                normalizer.compare_files(
                    candidate_path,
                    fixture_path,
                    profile=RETURN_WHILE_LEGACY_SCHEMA_TUPLE[0],
                    def_field_schema=RETURN_WHILE_LEGACY_SCHEMA_TUPLE[1],
                    ast_field_schema=RETURN_WHILE_LEGACY_SCHEMA_TUPLE[2],
                    return_while_mode=RETURN_WHILE_LEGACY_SCHEMA_TUPLE[3],
                )
            except normalizer.ProjectionError as error:
                require(
                    str(error) == "Call has unsupported name or call form",
                    f"legacy witness refusal changed to an unrelated projection error: {error}",
                )
                print("PASS unchanged lexical witness remains refused by legacy Return/While mode")
            else:
                raise CheckError("legacy Return/While mode unexpectedly accepted the IndexRead witness")

        if name == "return_while_lex_scan_witness":
            index_read_control_count += _return_while_index_read_plan_controls(
                normalizer, source_bytes, candidate_root,
            )
        if name in {"return_while_nested", "return_while_elsif"}:
            while_frame_control_count += _return_while_source_frame_controls(
                normalizer, name, source_bytes, candidate_root,
            )
        if name == "return_while_elsif":
            elsif_opener_control_count = _return_while_elsif_opener_controls(
                normalizer, source_bytes, candidate_root,
            )
        if name == "return_while_index_read_unless":
            selector_control_count = _return_while_index_read_selector_controls(
                normalizer, candidate_path, fixture_path,
            )

    require(len(RETURN_WHILE_INDEX_READ_POSITIVE_NAMES) == 7,
            "new-mode Return/While positive full-root roster changed")
    require(return_nodes == 9, f"positive Return count changed: {return_nodes}")
    require(legacy_success_count == 4, "legacy mode must preserve the four no-IndexRead positives")
    require(index_read_control_count == 18, "IndexRead root/identity/geometry/owner controls changed")
    require(selector_control_count == 2, "forbidden selector combinations did not run exactly twice")
    require(while_frame_control_count == 15, "source-paired While boundary control count changed")
    print(f"PASS If/elsif source-paired While boundary controls: {while_frame_control_count} cases")
    require(elsif_opener_control_count == 5, "authenticated elsif opener control count changed")
    print(f"PASS authenticated elsif Return/While opener controls: {elsif_opener_control_count} cases")
    print(f"PASS legacy Return/While compatibility: {legacy_success_count} successes and one witness refusal")
    print(f"PASS IndexRead plan identity/owner/geometry controls: {index_read_control_count} cases")
    print(f"PASS sealed IndexRead selector tuple controls: {selector_control_count} refusals")

    ungranted_count = _return_while_ungranted_index_read_fixture(
        normalizer, temp_root, env, artifacts,
    )
    require(ungranted_count == 1, "outside/safe IndexRead fixture refusal did not run exactly once")
    forged_gap_count = _return_while_forged_gap_control(normalizer, temp_root, env)
    require(forged_gap_count == 1, "forged Return/While end-gap control did not run exactly once")
    method_boundary_count = _return_while_method_boundary_controls(normalizer, temp_root)
    require(method_boundary_count == 3, "Return/While method-boundary controls did not run exactly three times")
    return projected_nodes, return_nodes


def _return_while_forged_gap_control(
    normalizer: Any,
    temp_root: Path,
    env: dict[str, str],
) -> int:
    """Reject a same-source While whose shortened end leaves an `end` in an Expressions gap."""
    source_path = FIXTURE_DIRECTORY / f"{RETURN_WHILE_FORGED_GAP_FIXTURE}.cr"
    source_bytes = source_path.read_bytes()
    require(
        hashlib.sha256(source_bytes).hexdigest() == RETURN_WHILE_FORGED_GAP_SOURCE_SHA256,
        "forged end-gap fixture identity changed",
    )
    pin_document, _pin_stdout = _emit_pin_ast(source_path, env=env)
    pin = dict(pin_document["pin"])
    pin.update({
        "ast": pin_document["ast"],
        "node_count": pin_document["node_count"],
        "root_kind": pin_document["root_kind"],
    })
    fixture = {
        "schema": 1,
        "profile": "source-span",
        "source": source_bytes.decode("utf-8"),
        "source_sha256": hashlib.sha256(source_bytes).hexdigest(),
        "pin": pin,
    }
    fixture_path = temp_root / f"{RETURN_WHILE_FORGED_GAP_FIXTURE}.source-span-pin.json"
    fixture_path.write_text(json.dumps(fixture, ensure_ascii=False, separators=(",", ":")))
    candidate_path = temp_root / f"{RETURN_WHILE_FORGED_GAP_FIXTURE}.candidate.json"
    wire, _signal = _emit_wire(fixture_path, candidate_path, env=env)
    rows = wire.get("cases")
    require(isinstance(rows, list) and len(rows) == 1, "forged-gap wire must contain one source row")
    row = rows[0]
    tree = row.get("tree") if isinstance(row, dict) else None
    candidate = tree.get("root") if isinstance(tree, dict) else None
    require(isinstance(candidate, dict), "forged-gap candidate root is missing")
    forged = copy.deepcopy(candidate)
    whiles = sorted(
        (node for node in _walk_candidate(forged) if node.get("kind") == "While"),
        key=lambda node: tuple(node.get("span", [])),
    )
    returns = [node for node in _walk_candidate(forged) if node.get("kind") == "Return"]
    require(len(whiles) == 2 and len(returns) == 1, "forged-gap source shape changed")
    outer, inner = whiles
    outer_span = outer.get("span")
    inner_span = inner.get("span")
    outer_children = outer.get("children")
    require(
        isinstance(outer_span, list) and len(outer_span) == 2
        and all(type(offset) is int for offset in outer_span)
        and isinstance(inner_span, list) and len(inner_span) == 2
        and all(type(offset) is int for offset in inner_span)
        and 0 <= inner_span[0] < inner_span[1] <= len(source_bytes)
        and inner_span[1] >= 3
        and source_bytes[inner_span[1] - 3:inner_span[1]] == b"end"
        and "end_span" not in outer and "end_span" not in inner
        and isinstance(outer_children, list) and len(outer_children) == 2,
        "forged-gap While source anchors changed",
    )
    outer["span"] = [outer_span[0], inner_span[1]]
    outer["children"] = [outer_children[0], returns[0]]

    projection = normalizer._return_while_projection_module()
    try:
        projection.build_return_while_projection_plan(source_bytes, forged)
    except projection.ReturnWhileProjectionError:
        print("PASS Return/While forged end-gap plan refusal")
        return 1
    raise CheckError("Return/While plan accepted an unmatched end between method statements")


def _return_while_method_boundary_controls(normalizer: Any, temp_root: Path) -> int:
    """Reject forged MethodBody boundaries and preserve its horizontal closing gap."""
    fixture_name = "return_while_nonfinal_method"
    source_path = FIXTURE_DIRECTORY / f"{fixture_name}.cr"
    source_bytes = source_path.read_bytes()
    candidate_path = temp_root / f"{fixture_name}.candidate.json"
    try:
        wire = json.loads(_read_bounded_artifact(candidate_path))
    except json.JSONDecodeError as error:
        raise CheckError(f"candidate wire is invalid for {fixture_name}: {error}") from error
    rows = wire.get("cases") if isinstance(wire, dict) else None
    require(isinstance(rows, list) and len(rows) == 1, "method-boundary wire must contain one source row")
    row = rows[0]
    tree = row.get("tree") if isinstance(row, dict) else None
    candidate = tree.get("root") if isinstance(tree, dict) else None
    require(
        isinstance(row, dict) and row.get("status") == "Complete" and isinstance(candidate, dict),
        "method-boundary wire has no complete candidate root",
    )

    def method_body_loop(root: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any]]:
        methods = [
            node for node in _walk_candidate(root)
            if node.get("kind") == "MethodDef" and node.get("name") == "run"
        ]
        require(len(methods) == 1, "method-boundary fixture must contain one run method")
        method = methods[0]
        method_children = method.get("children")
        require(isinstance(method_children, list) and len(method_children) == 2, "run method child shape changed")
        body = method_children[-1]
        body_children = body.get("children") if isinstance(body, dict) else None
        require(
            isinstance(body, dict) and body.get("kind") == "MethodBody"
            and isinstance(body_children, list) and len(body_children) == 1
            and body_children[0].get("kind") == "While",
            "run method must retain its single direct While body expression",
        )
        return method, body, body_children[0]

    projection = normalizer._return_while_projection_module()
    returns = [
        node for node in _walk_candidate(candidate)
        if node.get("kind") == "Return"
    ]
    require(len(returns) == 1, "method-boundary fixture Return shape changed")
    method, body, loop = method_body_loop(candidate)
    body_span = body.get("span")
    loop_span = loop.get("span")
    require(
        isinstance(body_span, list) and len(body_span) == 2
        and isinstance(loop_span, list) and len(loop_span) == 2
        and body_span == loop_span,
        "method-boundary fixture must begin with equal MethodBody/While spans",
    )
    baseline = projection.build_return_while_projection_plan(source_bytes, candidate)
    require(baseline.allows(returns[0]), "exact method-boundary fixture lost its Return grant")

    method_end = method.get("end_span")
    require(
        isinstance(method_end, list) and len(method_end) == 2
        and all(type(offset) is int for offset in method_end)
        and body_span[1] <= method_end[0]
        and source_bytes[method_end[0]:method_end[1]] == b"end",
        "method-boundary fixture MethodDef end anchor changed",
    )
    closing_gap = source_bytes[body_span[1]:method_end[0]]
    require(
        any(byte not in (0x20, 0x09) for byte in closing_gap),
        "method-boundary fixture must provide a non-horizontal closing gap to normalize",
    )
    horizontal_source = (
        source_bytes[:body_span[1]]
        + b" " * len(closing_gap)
        + source_bytes[method_end[0]:]
    )
    horizontal_plan = projection.build_return_while_projection_plan(horizontal_source, candidate)
    require(horizontal_plan.allows(returns[0]), "horizontal-only MethodBody closing gap lost its Return grant")
    require(
        projection._control_separator(horizontal_source, body_span[1], method_end[0], require_break=False)
        and not projection._control_separator(horizontal_source, body_span[1], method_end[0])
        and projection._control_separator(b"", 0, 0, require_break=False)
        and not projection._control_separator(b"", 0, 0),
        "optional closing gap must not weaken required-break statement separators",
    )
    print("PASS Return/While horizontal and empty closing separators remain admitted")

    widened = copy.deepcopy(candidate)
    _method, widened_body, _loop = method_body_loop(widened)
    widened_span = list(widened_body["span"])
    widened_span[1] += 1
    widened_body["span"] = widened_span
    try:
        projection.build_return_while_projection_plan(source_bytes, widened)
    except projection.ReturnWhileProjectionError:
        print("PASS Return/While wider MethodBody span refusal")
    else:
        raise CheckError("Return/While plan accepted a MethodBody span wider than its sole expression")

    shortened = copy.deepcopy(candidate)
    shortened_method, shortened_body, shortened_loop = method_body_loop(shortened)
    shortened_span = list(shortened_loop["span"])
    require(
        len(shortened_span) == 2 and type(shortened_span[0]) is int and type(shortened_span[1]) is int
        and shortened_span[1] >= 3
        and source_bytes[shortened_span[1] - 3:shortened_span[1]] == b"end"
        and shortened_loop.get("end_span") is None,
        "method-boundary While end anchor changed",
    )
    shortened_method_end = shortened_method.get("end_span")
    require(
        isinstance(shortened_method_end, list) and len(shortened_method_end) == 2
        and source_bytes[shortened_method_end[0]:shortened_method_end[1]] == b"end"
        and shortened_span[1] - 3 < shortened_method_end[0],
        "method-boundary MethodDef end anchor changed",
    )
    short_end = shortened_span[1] - 3
    require(
        source_bytes[short_end:shortened_method_end[0]].startswith(b"end"),
        "shortened MethodBody closing gap must begin with the unmatched While end",
    )
    shortened_loop_span = [shortened_span[0], short_end]
    shortened_loop["span"] = shortened_loop_span
    shortened_body["span"] = list(shortened_loop_span)
    require(
        shortened_body["span"] == shortened_loop["span"],
        "shortened MethodBody/While spans must remain equal for the closing-gap control",
    )
    try:
        projection.build_return_while_projection_plan(source_bytes, shortened)
    except projection.ReturnWhileProjectionError:
        print("PASS Return/While equal-span shortened MethodBody closing-end refusal")
    else:
        raise CheckError("Return/While plan accepted an unmatched end in the MethodBody closing gap")
    return 3


def _return_while_plan_lifetime_controls(normalizer: Any) -> int:
    projection = normalizer._return_while_projection_module()
    source = b""
    root = {"ref": 0, "kind": "Module", "span": [0, 0], "children": []}
    plan = projection.build_return_while_projection_plan(source, root)
    require(plan.matches(source, root), "Return/While plan refused its exact source root")
    require(not plan.matches(b"x", root), "Return/While plan accepted a different source")

    cloned_root = copy.deepcopy(root)
    require(cloned_root == root and cloned_root is not root, "equal-root clone control is malformed")
    require(not plan.matches(source, cloned_root), "Return/While plan accepted an equal-content cloned root")

    copied_plan = copy.deepcopy(plan)
    require(copied_plan.matches(source, root), "deep-copied plan lost its original root binding")
    copied_root = copy.deepcopy(root)
    require(copied_root == root and copied_root is not root, "copied-plan root control is malformed")
    require(not copied_plan.matches(source, copied_root), "deep-copied plan accepted a copied root")

    root["value"] = "mutated"
    require(not plan.matches(source, root), "Return/While plan accepted its mutated root")

    field_names = {item.name for item in fields(plan)}
    require("_root_lifetime" not in field_names, "InitVar root holder leaked into dataclasses.fields")
    require("_root_lifetime" not in asdict(plan), "InitVar root holder leaked into dataclasses.asdict")
    rendered = repr(plan)
    require(
        "_BoundRoot" not in rendered and "_root_lifetime" not in rendered,
        "Return/While plan repr exposed its root holder",
    )
    try:
        plan.source_sha256 = "mutable"
    except FrozenInstanceError:
        pass
    else:
        raise CheckError("Return/While projection plan is no longer frozen")
    return 10


def _compare(
    normalizer: Any,
    candidate_path: Path,
    fixture_path: Path,
) -> dict[str, Any]:
    return normalizer.compare_files(
        candidate_path,
        fixture_path,
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
    )


def _project(
    normalizer: Any,
    fixture: dict[str, Any],
    wire: dict[str, Any],
) -> dict[str, Any]:
    rows = wire.get("cases")
    require(isinstance(rows, list) and len(rows) == 1, "candidate wire must contain one source-span row")
    row = rows[0]
    require(isinstance(row, dict) and row.get("status") == "Complete", "candidate row must be Complete")
    tree = row.get("tree")
    require(isinstance(tree, dict) and isinstance(tree.get("root"), dict), "candidate row has no source tree")
    projector = normalizer.SourceSpanProjector(
        fixture["source"].encode("utf-8"),
        def_field_schema=DEF_SCHEMA,
        ast_field_schema=AST_SCHEMA,
    )
    return projector.project(tree["root"])


def _expect_projection_rejection(
    normalizer: Any,
    source: bytes,
    raw: dict[str, Any],
    *,
    label: str,
    context: str,
    while_statement_scope: bool,
    contains: str | None = None,
) -> None:
    kwargs: dict[str, Any] = {
        "def_field_schema": DEF_SCHEMA,
        "ast_field_schema": AST_SCHEMA,
    }
    projector = normalizer.SourceSpanProjector(source, **kwargs)
    try:
        projector.emit(
            copy.deepcopy(raw),
            context=context,
            while_statement_scope=while_statement_scope,
        )
    except normalizer.ProjectionError as error:
        if contains is not None and contains not in str(error):
            raise CheckError(f"{label} refused for an unexpected reason: {error}") from error
        return
    raise CheckError(f"negative control was accepted: {label}")


def _full_ast_mutations(normalizer: Any, fixture: dict[str, Any], wire: dict[str, Any]) -> int:
    result = _project(normalizer, fixture, wire)
    projected = result["ast"]
    expected = fixture["pin"]["ast"]
    require(normalizer.first_difference(projected, expected) is None, "baseline projected AST differs from pinned AST")
    while_node = _find_one(list(_walk_ast(projected)), "Crystal::While", "projected AST")

    wrong_span = copy.deepcopy(projected)
    mutated_while = _find_one(list(_walk_ast(wrong_span)), "Crystal::While", "mutated AST")
    require(mutated_while["location"] is not None, "projected While must have a full source location")
    mutated_while["location"]["byte_offset"] += 1
    require(
        normalizer.first_difference(wrong_span, expected) is not None,
        "full-AST comparison accepted a forged While start location",
    )

    swapped_children = copy.deepcopy(projected)
    mutated_while = _find_one(list(_walk_ast(swapped_children)), "Crystal::While", "mutated AST")
    require([child["edge"] for child in mutated_while["children"]] == ["cond", "body"], "While edge order changed")
    mutated_while["children"][0], mutated_while["children"][1] = (
        mutated_while["children"][1], mutated_while["children"][0]
    )
    require(
        normalizer.first_difference(swapped_children, expected) is not None,
        "full-AST comparison accepted swapped While condition/body ownership",
    )

    extra_field = copy.deepcopy(projected)
    mutated_while = _find_one(list(_walk_ast(extra_field)), "Crystal::While", "mutated AST")
    mutated_while["fields"]["unmeasured"] = True
    require(
        normalizer.first_difference(extra_field, expected) is not None,
        "full-AST comparison accepted an extra While field",
    )
    return 3


def _scope_controls(normalizer: Any, fixtures: dict[str, tuple[dict[str, Any], dict[str, Any]]]) -> int:
    nested_fixture, nested_wire = fixtures["method_while_nested"]
    source = nested_fixture["source"].encode("utf-8")
    raw_nodes = list(_walk_candidate(nested_wire["cases"][0]["tree"]["root"]))
    loops = [node for node in raw_nodes if node.get("kind") == "While"]
    require(len(loops) == 2, "nested fixture must provide two source-owned candidate While nodes")
    while_node = loops[1]
    _expect_projection_rejection(
        normalizer,
        source,
        while_node,
        label="While without the method-statement grant",
        context="expression",
        while_statement_scope=False,
        contains="narrow method-statement grant",
    )

    payload_mutant = copy.deepcopy(while_node)
    payload_mutant["value"] = "unmeasured"
    _expect_projection_rejection(
        normalizer,
        source,
        payload_mutant,
        label="While carrying unmeasured literal payload",
        context="expression",
        while_statement_scope=True,
        contains="exact two-child candidate shape",
    )
    metadata_mutant = copy.deepcopy(while_node)
    metadata_mutant["visibility"] = "Private"
    _expect_projection_rejection(
        normalizer,
        source,
        metadata_mutant,
        label="While carrying unrelated visibility metadata",
        context="expression",
        while_statement_scope=True,
        contains="exact two-child candidate shape",
    )

    direct_return = copy.deepcopy(while_node)
    direct_return_body = copy.deepcopy(direct_return["children"][1])
    direct_return_body["kind"] = "Return"
    direct_return_body["children"] = []
    direct_return["children"][1] = direct_return_body
    _expect_projection_rejection(
        normalizer,
        source,
        direct_return,
        label="Return directly inside a While body",
        context="expression",
        while_statement_scope=True,
        contains="Return inside a method While body",
    )

    nested_return = copy.deepcopy(while_node)
    nested_body = copy.deepcopy(nested_return["children"][1])
    require(
        isinstance(nested_body.get("children"), list) and nested_body["children"],
        "nested While body must provide a source-owned child for nested transfer control",
    )
    nested_if = copy.deepcopy(nested_body["children"][0])
    nested_if["kind"] = "If"
    nested_if["children"] = [{
        "kind": "Return",
        "span": list(nested_if["span"]),
        "children": [],
    }]
    nested_body["children"] = [nested_if]
    nested_return["children"][1] = nested_body
    _expect_projection_rejection(
        normalizer,
        source,
        nested_return,
        label="Return under nested control inside a While body",
        context="expression",
        while_statement_scope=True,
        contains="Return inside a method While body",
    )

    if_node = _find_one(raw_nodes, "If", "nested candidate wire")
    if_children = copy.deepcopy(if_node["children"])
    require(len(if_children) == 3, "nested candidate If must expose condition/then/else")
    condition_mutant = copy.deepcopy(if_node)
    condition_mutant["children"][0] = copy.deepcopy(while_node)
    _expect_projection_rejection(
        normalizer,
        source,
        condition_mutant,
        label="While injected into an If condition slot",
        context="expression",
        while_statement_scope=True,
        contains="narrow method-statement grant",
    )

    finite_fixture, finite_wire = fixtures["method_while_finite"]
    finite_nodes = list(_walk_candidate(finite_wire["cases"][0]["tree"]["root"]))
    assignment = next(
        node for node in finite_nodes
        if node.get("kind") == "Assign"
        and len(node.get("children", [])) == 2
        and node["children"][0].get("kind") == "Var"
    )
    rhs_mutant = copy.deepcopy(assignment)
    rhs_mutant["children"][1] = copy.deepcopy(
        next(node for node in finite_nodes if node.get("kind") == "While")
    )
    _expect_projection_rejection(
        normalizer,
        finite_fixture["source"].encode("utf-8"),
        rhs_mutant,
        label="While injected into an assignment RHS slot",
        context="method-statement",
        while_statement_scope=True,
        contains="narrow method-statement grant",
    )
    return 7


def _callback_scope_control(
    normalizer: Any,
    fixtures: dict[str, tuple[dict[str, Any], dict[str, Any]]],
) -> int:
    fixture, wire = fixtures["method_while_nested"]
    source = fixture["source"].encode("utf-8")
    while_node = _find_one(
        list(_walk_candidate(wire["cases"][0]["tree"]["root"])),
        "While",
        "callback scope control",
    )
    _expect_projection_rejection(
        normalizer,
        source,
        while_node,
        label="While in the call-block callback statement context",
        context="method-block-statement",
        while_statement_scope=False,
        contains="narrow method-statement grant",
    )
    _expect_projection_rejection(
        normalizer,
        source,
        while_node,
        label="method-statement grant cannot be used in a call-block callback context",
        context="method-block-statement",
        while_statement_scope=True,
        contains="narrow method-statement grant",
    )
    return 2


def main() -> int:
    artifacts_root = _artifact_directory_from_args(sys.argv[1:])
    artifacts = _ArtifactRetention(artifacts_root) if artifacts_root is not None else None
    tmp_root = Path(os.environ.get("TMPDIR", "/private/tmp")).resolve()
    tmp_root.mkdir(parents=True, exist_ok=True)
    normalizer = _load_normalizer()
    env = _crystal_env(tmp_root)
    total_pinned_nodes = 0
    fixture_wires: dict[str, tuple[dict[str, Any], dict[str, Any]]] = {}

    with tempfile.TemporaryDirectory(prefix="method-while-projection-", dir=tmp_root) as scratch:
        temp_root = Path(scratch)
        for name in FIXTURE_NAMES:
            fixture_path = FIXTURE_DIRECTORY / f"{name}.json"
            fixture = _load_fixture(fixture_path)
            candidate_path = temp_root / f"{name}.candidate.json"
            wire, signal = _emit_wire(fixture_path, candidate_path, env=env)
            result = _compare(normalizer, candidate_path, fixture_path)
            total_pinned_nodes += result["projected_node_count"]
            fixture_wires[name] = fixture, wire
            print(f"PASS full-ast {name}: {result['projected_node_count']} pinned nodes; {signal}")

        receiver_brace_control_count = _receiver_brace_cr_comment_controls(normalizer)
        print(f"PASS receiver-brace CR-comment controls: {receiver_brace_control_count} cases")
        elsif_chain_cr_comment_count = _elsif_chain_cr_comment_controls(normalizer)
        print(f"PASS If/elsif source-index CR-comment controls: {elsif_chain_cr_comment_count} cases")

        return_projection_nodes, return_nodes = _return_while_full_ast_comparisons(
            normalizer,
            temp_root,
            env,
            artifacts,
        )
        plan_lifetime_controls = _return_while_plan_lifetime_controls(normalizer)
        require(plan_lifetime_controls == 10, "plan lifetime control count changed")
        mutation_count = _full_ast_mutations(
            normalizer,
            *fixture_wires["method_while_nested"],
        )
        scope_count = _scope_controls(normalizer, fixture_wires)
        callback_count = _callback_scope_control(normalizer, fixture_wires)

    if artifacts is not None:
        artifacts.require_complete()
        print(f"PASS retained Return/While artifacts: {len(artifacts.completed)} fixtures / 24 files, {artifacts.total_bytes} bytes")
    print(
        f"PASS method-while projection: {len(FIXTURE_NAMES)} existing pinned full-AST comparisons, "
        f"{total_pinned_nodes} projected nodes, {mutation_count} full-AST mutations, "
        f"{scope_count + callback_count} scope refusals"
    )
    print(f"PASS Return/While exact-root plan lifetime: {plan_lifetime_controls} controls")
    print(
        f"PASS Return/While IndexRead mode: 7 positive full-root Pin comparisons, "
        f"{return_projection_nodes} projected nodes, {return_nodes} Return nodes; "
        "one separate expected full-root refusal"
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (CheckError, OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError) as error:
        print(f"method-while projection check failed: {error}", file=sys.stderr)
        raise SystemExit(1)
