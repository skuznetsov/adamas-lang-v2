#!/usr/bin/env python3
"""Closed source/schema binding for the explicit v5 candidate syntax wire.

This module deliberately audits a small, versioned field map.  It does not
normalize syntax or compare the candidate tree with Pin.
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import stat
from typing import Any


SCHEMA_ID = "adamas-v2-candidate-syntax-graph/v5"
SCHEMA_MAP = "tools/candidate/source_closure_candidate_schema_v5.json"
MAX_SCHEMA_BYTES = 256 * 1024
MAX_SOURCE_BYTES_EACH = 64 * 1024
# Coverage rows are compiler-source evidence, separate from captured input
# members. Parser growth must not silently widen the 64 KiB member wire cap.
MAX_COVERAGE_SOURCE_BYTES_EACH = 128 * 1024
MAX_SOURCE_BYTES_TOTAL = 2 * 1024 * 1024

EXPECTED_SOURCE_BINDINGS = {
    'src/adamas_v2/frontend/syntax_node.cr': '9b6d0d6164d24f4784ba641bd20302384b3cdf51a7b4bef4d756a1a262b1b464',
    'src/adamas_v2/frontend/syntax_tree.cr': 'bf82107abf8223435259f0be2797d9dc0cbcd21d038205e69baaf3696bab04ef',
    'src/adamas_v2/frontend/syntax_tree_validator.cr': 'a5fd66dbc8cde924815e2af5634dcff8eb85a961898bcc2cd81bb53c1373e9df',
    'src/adamas_v2/frontend/node_ref.cr': '82096e23a9b2ad396467ef1a5953e2e4d1f14ef6a36c19146f146b3d689b8fa8',
    'src/adamas_v2/frontend/source_span.cr': 'b3f51e35521a268f9e0c4266450dd2bc33bd6067b936e9a05761ad6093d923ad',
    'src/adamas_v2/frontend/raw_byte_range.cr': '416566bdbafb5e7526eae5571299df5393186febf309b4dfccff2bd5b9a87de1',
    'src/adamas_v2/frontend/source_revision.cr': '76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f',
    'src/adamas_v2/frontend/parser_types.cr': 'c411687ede8051fb09d82f8244d750d87d46753e1ede267875c55ad58e584292',
    'src/adamas_v2/frontend/parser.cr': '9d11498fe141912178004aa74d6977db62031afce85b1858f3305e487ef9e799',
    'src/adamas_v2/frontend/function_definition_parser.cr': '2d58b7380fc2c6ef8fac8f04266eb39c63a1b78284af5e928d5b95d613eade7a',
    'src/adamas_v2/frontend/source_span_syntax_payloads.cr': '87866307d6151203e13feeb6d991d6928d3d14f0b44bff92955cbee5c14b531b',
    'src/adamas_v2/frontend/block_parameter_metadata.cr': '6c29e417cfd79db1efa03325766eead9baddf1f14b07e5ad1476eb05cfffd1ff',
    'src/adamas_v2/frontend/parenthesized_brace_call_block_owner_validator.cr': '1c2621f485b2f081e6cbea31f2c79d36b38c56a312d00cd1cdbb94bddcb487e4',
    'src/adamas_v2/frontend/expression_parser.cr': 'b32b7be8a5a7785076b270a1dc5dbcc89b14b91920a5a70499a65eb770ccffe5',
    'src/adamas_v2/frontend/op_assignment_parser.cr': '62bd283c34e4506c9770d913da5153345b31d379a04d8096fc9f83f95dcd3774',
    'src/adamas_v2.cr': 'b0a890bd2eec92e4331e607b1438d1214dad89a7f79d5e73e80b0ecf9dc17df4',
    'src/adamas_v2/frontend/assignment_brace_call_block_parser.cr': 'c061fd8ab694f06f65f2fe5790997f9ecf0ac12aeba5a5100244ceb5f3f774fb',
    'src/adamas_v2/frontend/parse_session.cr': '19e0c051a0a0546b8004f2c6b44541dd0b4a1cea9a06e51279e9169a3a0c2d6f',
    'src/adamas_v2/frontend/syntax_node_expression_validator.cr': 'dca2e0c2a941c8d7bdbafacf1cc5fd8d51378329a919b10c797682a37381ff04',
    'src/adamas_v2/frontend/block_parameter_parser.cr': '9084f14681a9d10d3d644b385e49f90b58ea20453cb9bca64a7a4e94f3772fce',
    'src/adamas_v2/frontend/lex_scan_candidate.cr': '43667c48c84dbe57b8e0c80569712cdb9d71c10da4015ad25fa99d6462accd06',
    'src/adamas_v2/frontend/character_literal_shape_validator.cr': '8bde03bb9419d616bb3245968f90e4dd875d0d6d794450b43a8859499fea8e03',
    'src/adamas_v2/frontend/token_cursor.cr': 'c10b3e3a9f32ceab573bb297bb58b5fbb010b585273ebfb753391feacb5ed7ae',
    'src/adamas_v2/frontend/lexer_legacy_policy.cr': '184b56068ace09693ec102e819105436dd358564be4765901b76fa9cfd2b2211',
    'src/adamas_v2/frontend/lex_scan_engine.cr': '290b002f472e71c1ed937b519a492507f37bd6e5ea4d692e845f95d01739a03a',
    'src/adamas_v2/frontend/syntax_node_shape_validator.cr': '5147ddae13c9bc7df86913331c6145facbea47c4acd1112c093b0d61cb15a603',
    'src/adamas_v2/frontend/proc_literal_parser.cr': '87992dca09f3f40230ea3fe426adc8dca66d5516bf1448c4cec367274ac7111e',
    'src/adamas_v2/frontend/proc_literal_shape_validator.cr': '5fb04b99e2f4c77239b947cf40b976f77cb6575acbc218b5128e0089f6846955',
    'src/adamas_v2/frontend/proc_literal_ownership_validator.cr': 'c362f88dd4307b6690bd4eabe7c38df2f36a812c451ff9a9bed16f12516b0e50',
    'src/adamas_v2/frontend/loop_transfer_ownership_validator.cr': '90df463e14b473e7c5b04eab923f2ce591da51d72f7f0e7686096cd16baf4367',
    'src/adamas_v2/frontend/case_parser.cr': '782827a5c387ba1d4ce8258cb1ef7cd9d18c9fedeb44ef4a5dce1ed12ed65425',
    'src/adamas_v2/frontend/case_when_ownership_validator.cr': '4c3dd91aa6007b4dd89e6f61ee0682aa11e6b6fff90be776b51fa3a5a509a2ee',
    'src/adamas_v2/frontend/receiver_free_nominal_method_owner_validator.cr': '6d08912eaed2ff28a8e3378e6c381229e9edaf0135e864d7d45b4db09e281ac8',
    'src/adamas_v2/frontend/visibility_self_nominal_method_owner_validator.cr': '67afe8ab2730b45d39f489561f03df3b3b002be172a8097093cd6e7330e2d888',
    'src/adamas_v2/frontend/control_flow_parser.cr': 'f6b8909ffc8d4ca89d08cb726ca42109750fa09202ea60dec8bc9e754b12b531',
    'src/adamas_v2/frontend/prefix_not_support.cr': 'ff9461e1487d7c5d92a215dba0f49b99dff9edff57deb1322db2a28dc3a104e7',
    'src/adamas_v2/frontend/syntax_node_shape_input.cr': 'f6c3900825d1c881b1c3e893097fdfa3d167a627dfedae6c91a19134d85ac43c',
    'src/adamas_v2/frontend/if_chain_ownership_validator.cr': '6cabb7fb6a7794945d5aab63cda8f88e57b8fb19bc264c4c1daf2161b26c92e5',
    'src/adamas_v2/frontend/if_chain_source_index.cr': 'a2eb0b687c33c42d870e5d405b8900d53a1fefbd5636ab0e7ad8ed45f052bd9f',
    'src/adamas_v2/frontend/receiver_brace_postfix_control_body_validator.cr': 'c5357e6f187e4e98f4659001f154825c938d4daf9ed7b67dac52d46cbcae268b',
    'src/adamas_v2/frontend/receiver_brace_postfix_control_owner_validator.cr': 'a3bcd68eb83f74b38b190bad2cbc15cc53ed2d61bda9b0e1a04c05c1dda2e38b',
    'src/adamas_v2/frontend/receiver_brace_postfix_control_parser.cr': 'a901a1c0f617c2a6b9fc5ad8761b8b3c5a3df81cff8192d973ef4207067e7731',
    'src/adamas_v2/frontend/receiver_brace_postfix_control_source_index.cr': '484d3d5b121788f6db626762b414695e1ee91e79ac7624aa57baf969360a3138',
    'src/adamas_v2/native/scalar_lowering.cr': 'd2eb3ff54994c111cf6fd4c8805be49ef3ba53f8caa308df80c861e0d1c44be1',
    'src/adamas_v2/frontend/assignment_rhs_if_expression_parser.cr': '0862840e24fda7cfb11f80d6935ed7cae7e9126249515c037221f47cfeaf84f7',
    'src/adamas_v2/frontend/assignment_rhs_if_owner_validator.cr': '527031e814f002c63d8cd035ee47aaae4a5cea6f2053bea083766325f404fccf',
    'src/adamas_v2/frontend/assignment_rhs_if_source_index.cr': '4c2c5faed79cc28c50d702c2c911e97548b34ed54adba85594b1cf0a3b1f45d8',
    'src/adamas_v2/frontend/method_parser.cr': 'd910567012759658f3f910d84dad5edc04a717560b3e7706c756d4bfdf15f5ed',
    'src/adamas_v2/frontend/named_call_argument_parser.cr': 'd537b0fd4aad2e70fc8ccf0d98baa2ae86b7eccdd2a5b53967e60eb4371e0d5f',
    'src/adamas_v2/frontend/named_call_argument_shape_validator.cr': '3ef6a2ed5109b8fe885448b047ad818745678b13d90cb0f01c35fd3f8b3205cb',
    'src/adamas_v2/frontend/named_call_arguments_call_block_owner_validator.cr': '8066318174d4c5f4680cd08ae605f1c00dad445afcb9d2cdc4cd3f01ab8761ed',
    'src/adamas_v2/frontend/named_call_arguments_owner_validator.cr': '04d55dd011f398b8665f66e1f7de49b4c254b47a7cbff63bbad6c743e75542ba',
    'src/adamas_v2/frontend/named_call_arguments_source_index.cr': 'f1b87ff6e0b2fe1566ea717d7fce7b15d7887f1e6221778401bf094fdef793aa',
    'src/adamas_v2/frontend/type_parser.cr': '9f9cdddb922de963de3ba1a0b757a19a482e6d05957014e0f05413e1f90732c7',
    'src/adamas_v2/frontend/nominal_declaration_parser.cr': 'f0ba1d148a9ffd0869c2918760faa9ac1f44000f84dca4e9dc057de8e31133cb',
    'src/adamas_v2/frontend/nominal_member_parser.cr': '95f05007f5ad446fcef69394d228766f11932477d5d5bc38bcc86f49c5a6a9d6',
    'src/adamas_v2/frontend/constant_member_parser.cr': 'e2d6c5a315663f69fc550d554572babcdc210f298914c52df382da8368aa46c3',
    'src/adamas_v2/frontend/syntax_source_layout.cr': 'd2d102fac4dc5213674fda3b23b09ba98e0f17dc5ae430795b3fb787e8abfc4e',
    'src/adamas_v2/frontend/syntax_node_declaration_validator.cr': '2ee970fd714c15013d70d7702adc8bae808cfb2d4743b04432967ef2dddc820e',
    'src/adamas_v2/frontend/type_composition_ownership_validator.cr': '7700365503d94a925b7c2115137fcc8d9fdf590f6c8b5dd659bc3ba0c96aef33',
    'src/adamas_v2/frontend/type_alias_ownership_validator.cr': '38b1438fc05296c5628c305d8ea420c9e7181151091b269ac5f9cfcf92c7c68b',
    'src/adamas_v2/frontend/begin_rescue_ownership_validator.cr': '7c60dd47ddd4c05d0431464014b7c69c1de6a6323f42c0564771aa5b9baa647e',
    'src/adamas_v2/frontend/begin_rescue_parser.cr': '17eef24fc0762af19d1b1c31d5bd9fdd8204aefc887d5819825be266bb7bbdb3',
    'src/adamas_v2/frontend/begin_rescue_body_parser.cr': 'd67ff6009b8d3d5a3ea982d5088433eed5bd7437bd03b5490e336e4359aab418',
    'src/adamas_v2/frontend/begin_rescue_shape_validator.cr': '63dcbaf9f8f595b238118627c3822ffc3a8e7aee42de9ec74f09f8e002880897',
    'src/adamas_v2/frontend/begin_rescue_source_index.cr': '260be8e8623f3eced81663ffae68cd900c35125074a2dc9d9f700c326148f892',
    'src/adamas_v2/frontend/named_call_arguments_interpolation_inventory.cr': 'c5749a9d543d1bdfb744a9273f824c54d471b2053e79a0e8d577e5127dbced5d',
    'src/adamas_v2/frontend/index_read_parser.cr': 'cb9988e9e9d4fb44fee3c3b4fe42c1b21d963b339931970cf815fe2c84bad71e',
    'src/adamas_v2/frontend/index_write_parser.cr': 'eda3f38e6af222fce2c6935d6b57eac809a41d40fa965667f8613a20e59f8e38',
    'src/adamas_v2/frontend/exclusive_index_range_parser.cr': '93fda231c8759839e838e024284bc1e482b40537d27298d729f89b96a123c1ee',
    'src/adamas_v2/frontend/exclusive_index_range_ownership_validator.cr': '6b3701d60aa9dc69af7d43a692adcd079b6e4e0ddca9998bd26bff4671d871a7',
    'src/adamas_v2/frontend/return_while_ownership_validator.cr': 'eed71bafbe2ac29bcda79e2a88467f066c6c1bfcf6caf5729ae4f87e631ab3a1',
    'src/adamas_v2/frontend/tuple_literal_parser.cr': 'e49a5a4f2e8b3175c45d96a288fbad1a257662b8260aa373e95a93c258c281e7',
    'src/adamas_v2/frontend/tuple_literal_validator.cr': 'b56628ff9656841adf7ae890a0a384992a67fb0a28877839571bef7aaf813c13',
}

EXPECTED_ENUM_DOMAINS = {'CallForm': ['Operator',
              'Implicit',
              'ParenthesizedDirect',
              'ImplicitArguments',
              'NominalProperty',
              'Receiver',
              'ReceiverParenthesized',
              'ReceiverParenthesizedShorthand',
              'IndexRead',
              'IndexReadSafe',
              'IndexWrite'],
 'DeclarationVisibility': ['Private', 'Protected'],
 'IntegerLiteralKind': ['Decimal', 'HexUInt8', 'DecimalUInt64'],
 'ParseIssueCode': ['InvalidEncoding',
                    'LexicalError',
                    'LeadingZeroInteger',
                    'UnexpectedToken',
                    'ExpectedExpression',
                    'ExpectedRightParen',
                    'SelfInitialization',
                    'InvalidAssignmentTarget',
                    'UnsupportedSyntax',
                    'IntegerOutOfRange',
                    'NestingLimit',
                    'NodeLimit',
                    'AstDepthLimit'],
 'ParseStatus': ['Complete', 'Rejected', 'Unsupported', 'BudgetExceeded'],
 'SyntaxNodeKind': ['Nop',
                    'Expressions',
                    'ExpressionsParen',
                    'NumberLiteral',
                    'Var',
                    'Call',
                    'CallWithBlock',
                    'Block',
                    'Assign',
                    'OpAssign',
                    'ClassVariable',
                    'BoolLiteral',
                    'If',
                    'While',
                    'FunctionDef',
                    'FunctionSignature',
                    'Parameter',
                    'TypeName',
                    'FunctionBody',
                    'StringLiteral',
                    'Require',
                    'Path',
                    'PathSegment',
                    'TypeParameterList',
                    'TypeParameter',
                    'NominalBody',
                    'EnumBody',
                    'EnumMember',
                    'ModuleDef',
                    'ClassDef',
                    'EnumDef',
                    'VisibilityModifier',
                    'InstanceVariable',
                    'ReadInstanceVar',
                    'TypeDeclaration',
                    'TypedLocalDeclaration',
                    'MethodDef',
                    'MethodSignature',
                    'MethodParameter',
                    'InstanceVariableParameter',
                    'MethodBody',
                    'Unless',
                    'Or',
                    'Return',
                    'MethodSelfReceiver',
                    'SelfType',
                    'And',
                    'Ternary',
                    'NilableType',
                    'NilLiteral',
                    'ParameterDefault',
                    'NilPredicate',
                    'NilableCast',
                    'ShorthandBlock',
                    'ImplicitBlockReceiver',
                    'GenericType',
                    'Case',
                    'WhenArm',
                    'WhenHeader',
                    'WhenBody',
                    'ElseArm',
                    'UnionType',
                    'GroupedType',
                    'Not',
                    'HashLiteral',
                    'ArrayLiteral',
                    'IsAPredicate',
                    'CharLiteral',
                    'MethodKeywordSeparator',
                    'ProcLiteral',
                    'ProcLiteralArrow',
                    'ProcLiteralParameter',
                    'ProcLiteralBody',
                    'Break',
                    'Next',
                    'NamedArgument',
                    'TypeAlias',
                    'BeginRescue',
                    'RescueArm',
                    'RescueTypeList',
                    'RangeLiteral',
                    'TupleLiteral']}


class CandidateSchemaV5Error(ValueError):
    """The closed candidate wire map or one of its source bindings is stale."""


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _reject_duplicate_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise CandidateSchemaV5Error(f"duplicate JSON key: {key}")
        result[key] = value
    return result


def _open_absolute_directory(path: Path, label: str) -> int:
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    directory = getattr(os, "O_DIRECTORY", 0)
    cloexec = getattr(os, "O_CLOEXEC", 0)
    if not (nofollow and directory):
        raise CandidateSchemaV5Error("platform lacks no-follow directory opens")
    if not path.is_absolute() or Path(os.path.normpath(str(path))) != path:
        raise CandidateSchemaV5Error(f"{label} path must be canonical and absolute")
    fd = -1
    try:
        fd = os.open("/", os.O_RDONLY | directory | nofollow | cloexec)
        for component in path.parts[1:]:
            if component in ("", ".", ".."):
                raise CandidateSchemaV5Error(f"{label} path has a noncanonical component")
            next_fd = os.open(component, os.O_RDONLY | directory | nofollow | cloexec, dir_fd=fd)
            os.close(fd)
            fd = next_fd
        return fd
    except CandidateSchemaV5Error:
        if fd >= 0:
            os.close(fd)
        raise
    except OSError as exc:
        if fd >= 0:
            os.close(fd)
        raise CandidateSchemaV5Error(f"cannot open nonsymlink {label} directory: {exc}") from exc


def _read_regular_at(parent_fd: int, name: str, cap: int, label: str) -> bytes:
    if type(cap) is not int or cap < 0 or cap > MAX_SOURCE_BYTES_TOTAL:
        raise CandidateSchemaV5Error(f"{label} cap must be an exact integer within the schema audit bound")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    nonblocking = getattr(os, "O_NONBLOCK", 0)
    if not (nofollow and nonblocking):
        raise CandidateSchemaV5Error("platform lacks no-follow/nonblocking file opens")
    if type(name) is not str or not name or "\x00" in name or "/" in name or name in {".", ".."}:
        raise CandidateSchemaV5Error(f"{label} is not a single safe filename")
    fd = -1
    try:
        fd = os.open(name, os.O_RDONLY | nofollow | nonblocking | getattr(os, "O_CLOEXEC", 0), dir_fd=parent_fd)
        before = os.fstat(fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size < 0 or before.st_size > cap:
            raise CandidateSchemaV5Error(f"{label} is not a regular file within its {cap} byte cap")
        parts: list[bytes] = []
        size = 0
        while True:
            part = os.read(fd, min(65536, cap + 1 - size))
            if not part:
                break
            size += len(part)
            if size > cap:
                raise CandidateSchemaV5Error(f"{label} exceeded its {cap} byte cap while reading")
            parts.append(part)
        after = os.fstat(fd)
        identity = lambda row: (row.st_dev, row.st_ino, row.st_size, row.st_mtime_ns, row.st_ctime_ns)
        if identity(before) != identity(after) or size != before.st_size:
            raise CandidateSchemaV5Error(f"{label} changed while it was read")
        return b"".join(parts)
    except CandidateSchemaV5Error:
        raise
    except OSError as exc:
        raise CandidateSchemaV5Error(f"cannot read {label} as a regular nonsymlink file: {exc}") from exc
    finally:
        if fd >= 0:
            os.close(fd)


def _read_regular(path: Path, cap: int, label: str) -> bytes:
    if not isinstance(path, Path) or "\x00" in str(path):
        raise CandidateSchemaV5Error(f"{label} path must be a NUL-free pathlib path")
    if not path.is_absolute() or len(path.parts) < 2:
        raise CandidateSchemaV5Error(f"{label} path must be absolute")
    parent = _open_absolute_directory(path.parent, label)
    try:
        return _read_regular_at(parent, path.name, cap, label)
    finally:
        os.close(parent)


def _read_source_beneath(root: Path, relative: str) -> bytes:
    if type(relative) is not str or "\x00" in relative or not relative.startswith("src/") or "\\" in relative:
        raise CandidateSchemaV5Error("coverage source path is not canonical")
    parts = relative.split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise CandidateSchemaV5Error("coverage source path has an unsafe component")
    parent = _open_absolute_directory(root, "repository root")
    try:
        for part in parts[:-1]:
            next_fd = os.open(
                part,
                os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0),
                dir_fd=parent,
            )
            os.close(parent)
            parent = next_fd
        return _read_regular_at(parent, parts[-1], MAX_COVERAGE_SOURCE_BYTES_EACH, relative)
    except CandidateSchemaV5Error:
        raise
    except OSError as exc:
        raise CandidateSchemaV5Error(f"cannot traverse coverage source without following links: {relative}: {exc}") from exc
    finally:
        os.close(parent)


def _strict_json(raw: bytes, label: str) -> Any:
    try:
        text = raw.decode("utf-8", "strict")
        return json.loads(text, object_pairs_hook=_reject_duplicate_keys, parse_constant=lambda value: (_ for _ in ()).throw(CandidateSchemaV5Error(f"invalid JSON constant {value}")))
    except CandidateSchemaV5Error:
        raise
    except (UnicodeDecodeError, json.JSONDecodeError, RecursionError, ValueError) as exc:
        raise CandidateSchemaV5Error(f"{label} is not strict UTF-8 JSON: {exc}") from exc


def _read_enum(source: str, enum_name: str, label: str) -> list[str]:
    match = re.search(
        rf"^\s*enum\s+{re.escape(enum_name)}\s*\n(?P<body>.*?)^\s*end\s*$",
        source,
        re.MULTILINE | re.DOTALL,
    )
    if match is None:
        raise CandidateSchemaV5Error(f"{label} is missing enum {enum_name}")
    values = re.findall(r"^\s{4}([A-Za-z][A-Za-z0-9_]*)\s*$", match.group("body"), re.MULTILINE)
    if not values or len(values) != len(set(values)):
        raise CandidateSchemaV5Error(f"{label}.{enum_name} is empty or duplicated")
    return values


def _field_rows(value: Any, label: str) -> list[dict[str, Any]]:
    if type(value) is not list or any(type(row) is not dict for row in value):
        raise CandidateSchemaV5Error(f"{label} must be an array of objects")
    return value


def _require_nonempty_text(value: Any, label: str) -> str:
    if type(value) is not str or not value.strip():
        raise CandidateSchemaV5Error(f"{label} must be a nonempty string")
    return value


def _validate_getter_inventory(value: Any) -> list[dict[str, Any]]:
    rows = _field_rows(value, "coverage.getter_inventory")
    expected_fields = {"citation", "crystal_type", "encoding", "nullability", "wire_name"}
    for index, row in enumerate(rows):
        if set(row) != expected_fields:
            raise CandidateSchemaV5Error(f"getter row {index} has unknown or missing fields")
        for field in ("citation", "crystal_type", "encoding", "wire_name"):
            _require_nonempty_text(row[field], f"getter row {index}.{field}")
        if type(row["nullability"]) is not str or row["nullability"] not in {"required", "nullable"}:
            raise CandidateSchemaV5Error(f"getter row {index}.nullability is unsupported")
    return rows


def _validate_transport_identity(value: Any) -> dict[str, Any]:
    expected_fields = {"citation", "crystal_type", "encoding", "identity_contract", "wire_name"}
    if type(value) is not dict or set(value) != expected_fields:
        raise CandidateSchemaV5Error("transport identity has unknown or missing fields")
    for field in expected_fields:
        _require_nonempty_text(value[field], f"transport identity.{field}")
    if value["wire_name"] != "ref" or value["crystal_type"] != "NodeRef":
        raise CandidateSchemaV5Error("transport identity must preserve the NodeRef property")
    return value


def _validate_nested_payloads(value: Any) -> None:
    if type(value) is not dict or set(value) != {"block_parameter", "integer_literal"}:
        raise CandidateSchemaV5Error("nested payload contract has unknown or missing rows")
    block = value["block_parameter"]
    if type(block) is not dict or set(block) != {"fields", "order"}:
        raise CandidateSchemaV5Error("block-parameter payload row has unknown or missing fields")
    if type(block["fields"]) is not list or block["fields"] != ["name", "name_span"]:
        raise CandidateSchemaV5Error("block-parameter payload fields changed")
    _require_nonempty_text(block["order"], "block-parameter payload order")

    integer = value["integer_literal"]
    if type(integer) is not dict or set(integer) != {"fields", "value_encoding"}:
        raise CandidateSchemaV5Error("integer-literal payload row has unknown or missing fields")
    if type(integer["fields"]) is not list or integer["fields"] != ["kind", "raw_spelling", "value"]:
        raise CandidateSchemaV5Error("integer-literal payload fields changed")
    _require_nonempty_text(integer["value_encoding"], "integer-literal payload value_encoding")


def _validate_parse_result_contract(value: Any, statuses: Any) -> None:
    expected_fields = {"citations", "invariant", "issue_fields", "properties", "range_variants", "statuses"}
    if type(value) is not dict or set(value) != expected_fields:
        raise CandidateSchemaV5Error("parse result contract has unknown or missing fields")
    if type(value["citations"]) is not list or any(type(item) is not str or not item.strip() for item in value["citations"]):
        raise CandidateSchemaV5Error("parse result citations are malformed")
    _require_nonempty_text(value["invariant"], "parse result invariant")
    if value["issue_fields"] != ["code", "message", "range"]:
        raise CandidateSchemaV5Error("parse result issue fields changed")
    if value["properties"] != ["revision", "status", "issue", "tree"]:
        raise CandidateSchemaV5Error("parse result properties changed")
    if value["range_variants"] != ["SourceSpan", "RawByteRange"]:
        raise CandidateSchemaV5Error("parse result range variants changed")
    if value["statuses"] != statuses:
        raise CandidateSchemaV5Error("parse result status domain changed")


def _validate_tree_contract(value: Any) -> None:
    expected_fields = {
        "citations", "edge_rule", "exact_object_check", "raw_graph_policy",
        "source_ownership", "table_order", "topology",
    }
    if type(value) is not dict or set(value) != expected_fields:
        raise CandidateSchemaV5Error("tree graph contract has unknown or missing fields")
    if type(value["citations"]) is not list or any(type(item) is not str or not item.strip() for item in value["citations"]):
        raise CandidateSchemaV5Error("tree graph citations are malformed")
    for field in expected_fields - {"citations"}:
        _require_nonempty_text(value[field], f"tree graph contract.{field}")


def load_verified_schema(repo_root: Path, schema_path: Path | None = None) -> dict[str, Any]:
    """Load only the explicit v5 closed map and fail on any drift."""
    return load_verified_schema_binding(repo_root, schema_path)[0]


def load_verified_schema_binding(repo_root: Path, schema_path: Path | None = None) -> tuple[dict[str, Any], str]:
    """Load v5 and return its exact caller-bindable map byte digest."""
    if not isinstance(repo_root, Path) or "\x00" in str(repo_root):
        raise CandidateSchemaV5Error("repository root must be a NUL-free pathlib path")
    try:
        root = repo_root.resolve(strict=True)
    except (OSError, RuntimeError, ValueError) as exc:
        raise CandidateSchemaV5Error(f"repository root cannot be resolved canonically: {exc}") from exc
    if root != repo_root or not root.is_dir():
        raise CandidateSchemaV5Error("repository root must be canonical and absolute")
    path = root / SCHEMA_MAP if schema_path is None else schema_path
    if not isinstance(path, Path) or "\x00" in str(path):
        raise CandidateSchemaV5Error("schema map path must be a NUL-free pathlib path")
    if not path.is_absolute():
        raise CandidateSchemaV5Error("schema map path must be absolute")
    raw = _read_regular(path, MAX_SCHEMA_BYTES, "candidate schema map")
    document = _strict_json(raw, "candidate schema map")
    if type(document) is not dict or set(document) != {
        "capture_limits", "coverage", "coverage_sources", "enum_domains", "parse_result",
        "schema_id", "source_unit_key_policy", "tree_contract", "version",
    } or document.get("schema_id") != SCHEMA_ID or type(document.get("version")) is not int or document.get("version") != 5:
        raise CandidateSchemaV5Error("candidate schema map identity is unsupported")

    limits = document["capture_limits"]
    expected_limits = {
        "artifact_bytes_per_member": 16 * 1024 * 1024,
        "artifact_bytes_per_run": 256 * 1024 * 1024,
        "run_index_bytes": 128 * 1024,
        "members": 256,
        "source_bytes_per_member": MAX_SOURCE_BYTES_EACH,
        "source_bytes_per_run": MAX_SOURCE_BYTES_TOTAL,
        "verified_view_bytes": 128 * 1024,
    }
    if (
        type(limits) is not dict
        or set(limits) != set(expected_limits)
        or any(type(limits[key]) is not int or limits[key] != expected for key, expected in expected_limits.items())
    ):
        raise CandidateSchemaV5Error("candidate capture caps differ from the reviewed hard limits")
    source_unit_policy = document["source_unit_key_policy"]
    if type(source_unit_policy) is not dict or source_unit_policy != {
        "workspace_id": "adamas-v2-source-closure",
        "uri_template": "source-closure://{manifest_sha256}/{member_path}",
        "resolution_root_template": "closure:{closure_sha256}",
        "envelope_fields": ["workspace_id", "uri", "resolution_root_id"],
    }:
        raise CandidateSchemaV5Error("SourceUnitKey derivation policy changed")

    source_rows = _field_rows(document.get("coverage_sources"), "coverage_sources")
    if len(source_rows) != len(EXPECTED_SOURCE_BINDINGS):
        raise CandidateSchemaV5Error("coverage source roster length changed")
    prepared_rows: list[tuple[str, str]] = []
    observed_paths: set[str] = set()
    for row in source_rows:
        if set(row) != {"path", "lines", "sha256"}:
            raise CandidateSchemaV5Error("coverage source row has unknown or missing fields")
        relative = row["path"]
        if type(relative) is not str or not relative or "\x00" in relative or relative in observed_paths:
            raise CandidateSchemaV5Error("coverage source path is duplicated or malformed")
        parts = relative.split("/")
        if not relative.startswith("src/") or "\\" in relative or any(part in ("", ".", "..") for part in parts):
            raise CandidateSchemaV5Error("coverage source path is not canonical")
        if type(row["lines"]) is not str or not row["lines"]:
            raise CandidateSchemaV5Error(f"coverage source line citation is malformed: {relative}")
        if type(row["sha256"]) is not str or re.fullmatch(r"[0-9a-f]{64}", row["sha256"]) is None:
            raise CandidateSchemaV5Error(f"coverage source digest is malformed: {relative}")
        observed_paths.add(relative)
        prepared_rows.append((relative, row["sha256"]))
    if observed_paths != set(EXPECTED_SOURCE_BINDINGS):
        raise CandidateSchemaV5Error("coverage source roster differs from the independently bound paths")

    observed_bindings: dict[str, str] = {}
    source_bytes: dict[str, bytes] = {}
    total = 0
    for relative, expected_digest in prepared_rows:
        data = _read_source_beneath(root, relative)
        digest = _sha256(data)
        if digest != expected_digest:
            raise CandidateSchemaV5Error(f"coverage source drift: {relative}")
        observed_bindings[relative] = digest
        source_bytes[relative] = data
        total += len(data)
        if total > MAX_SOURCE_BYTES_TOTAL:
            raise CandidateSchemaV5Error("coverage source files exceed the 2 MiB audit cap")
    if observed_bindings != EXPECTED_SOURCE_BINDINGS:
        raise CandidateSchemaV5Error("coverage source roster or caller-bound source hashes changed")

    try:
        sources = {path: data.decode("utf-8", "strict") for path, data in source_bytes.items()}
    except UnicodeDecodeError as exc:
        raise CandidateSchemaV5Error(f"coverage source is not UTF-8: {exc}") from exc
    enum_sources = {
        "SyntaxNodeKind": ("src/adamas_v2/frontend/syntax_node.cr", "syntax_node.cr"),
        "CallForm": ("src/adamas_v2/frontend/syntax_node.cr", "syntax_node.cr"),
        "DeclarationVisibility": ("src/adamas_v2/frontend/syntax_node.cr", "syntax_node.cr"),
        "IntegerLiteralKind": ("src/adamas_v2/frontend/source_span_syntax_payloads.cr", "source_span_syntax_payloads.cr"),
        "ParseStatus": ("src/adamas_v2/frontend/parser_types.cr", "parser_types.cr"),
        "ParseIssueCode": ("src/adamas_v2/frontend/parser_types.cr", "parser_types.cr"),
    }
    enum_domains = document.get("enum_domains")
    coverage_enum_domains = document.get("coverage", {}).get("enum_domains") if type(document.get("coverage")) is dict else None
    if (
        type(enum_domains) is not dict
        or set(enum_domains) != set(enum_sources)
        or type(coverage_enum_domains) is not dict
        or coverage_enum_domains != enum_domains
    ):
        raise CandidateSchemaV5Error("closed enum domain roster changed")
    if enum_domains != EXPECTED_ENUM_DOMAINS:
        raise CandidateSchemaV5Error("v5 enum domains differ from the independently reviewed closed domain")
    for enum_name, (source_path, label) in enum_sources.items():
        expected = enum_domains[enum_name]
        observed = _read_enum(sources[source_path], enum_name, label)
        if type(expected) is not list or expected != observed:
            raise CandidateSchemaV5Error(f"closed enum values drifted for {enum_name}")

    coverage = document.get("coverage")
    if type(coverage) is not dict or set(coverage) != {
        "completeness_rule", "enum_domains", "getter_inventory", "nested_payloads",
        "source_range_contract", "syntax_node_semantic_facts", "transport_identity",
        "transport_identity_fact",
    }:
        raise CandidateSchemaV5Error("coverage contract is missing")
    # The prose stays descriptive; only its shape/types and the executable
    # getter, payload, and identity facts below are treated as contract.
    _require_nonempty_text(coverage["completeness_rule"], "coverage.completeness_rule")
    _require_nonempty_text(coverage["source_range_contract"], "coverage.source_range_contract")
    if type(coverage["syntax_node_semantic_facts"]) is not int or coverage["syntax_node_semantic_facts"] != 15:
        raise CandidateSchemaV5Error("candidate semantic fact count changed")
    if type(coverage["transport_identity_fact"]) is not int or coverage["transport_identity_fact"] != 1:
        raise CandidateSchemaV5Error("transport identity fact count changed")
    properties = _validate_getter_inventory(coverage.get("getter_inventory"))
    property_names = [row["wire_name"] for row in properties]
    if len(property_names) != 15 or len(set(property_names)) != 15:
        raise CandidateSchemaV5Error("candidate semantic property contract must contain exactly 15 unique facts")
    if set(property_names) != {
        "kind", "span", "name", "value", "call_form", "name_span", "path_is_absolute",
        "is_struct", "is_abstract", "visibility", "end_span", "integer_literal",
        "header_span", "children", "block_parameters",
    }:
        raise CandidateSchemaV5Error("candidate semantic property roster changed")

    node_source = sources["src/adamas_v2/frontend/syntax_node.cr"]
    declared_getters = {
        name: re.sub(r"\s+", "", type_text)
        for name, type_text in re.findall(r"^\s*getter\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([^\n#]+)", node_source, re.MULTILINE)
    }
    method_properties = {
        name: re.sub(r"\s+", "", type_text)
        for name, type_text in re.findall(r"^\s*def\s+(children|block_parameters)\s*:\s*([^\n]+)", node_source, re.MULTILINE)
    }
    declared_properties = {row["wire_name"]: re.sub(r"\s+", "", row["crystal_type"]) for row in properties}
    _validate_transport_identity(coverage.get("transport_identity"))
    _validate_nested_payloads(coverage.get("nested_payloads"))
    declared_getters["ref"] = declared_getters.pop("ref", "")
    if declared_properties != {key: value for key, value in {**declared_getters, **method_properties}.items() if key != "ref"}:
        raise CandidateSchemaV5Error("candidate field map does not match all declared SyntaxNode accessors")
    if declared_getters.get("ref") != "NodeRef" or len(declared_getters) != 14 or method_properties != {
        "children": "Array(NodeRef)", "block_parameters": "Array(BlockParameterMetadata)"
    }:
        raise CandidateSchemaV5Error("SyntaxNode getter or computed-property declaration set changed")

    parse_result = document["parse_result"]
    _validate_parse_result_contract(parse_result, document["enum_domains"]["ParseStatus"])
    tree_contract = document["tree_contract"]
    _validate_tree_contract(tree_contract)
    return document, _sha256(raw)
