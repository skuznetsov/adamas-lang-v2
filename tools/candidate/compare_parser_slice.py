#!/usr/bin/env python3
"""Compare bounded Adamas parser fixtures with the pinned Crystal AST."""

from __future__ import annotations

import argparse
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


PIN = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
MAX_FUNCTION_SOURCE_BYTES = 64 * 1024
MAX_FUNCTION_FIXTURES = 100
MAX_SOURCE_UNIT_FIXTURES = 100
MAX_NOMINAL_SOURCE_BYTES = 64 * 1024
MAX_NOMINAL_FIXTURES = 100
MAX_SOURCE_SPAN_BYTES = 64 * 1024
NOMINAL_EXPECTATIONS = {
    "oracle": {
        "module_only",
        "nested_declaration_matrix",
        "generic_class_header",
        "generic_module_header",
        "abstract_class",
        "private_protected_wrappers",
        "reopened_module_contributions",
        "absolute_declaration_and_super_paths",
        "space_after_path_separator",
        "require_then_module",
        "same_name_class_struct_contributions",
        "nested_then_qualified_reopening",
        "method_in_nominal_body",
        "instance_variable_type_declaration",
        "class_variable_compound_assignment",
        "class_variable_minus_compound_assignment",
        "class_variable_star_compound_assignment",
    },
    "unsupported": {
        "public_enum",
        "space_before_path_separator",
        "generic_superclass_application",
        "qualified_function_type",
        "generic_function_type",
        "union_function_type",
        "qualified_expression",
        "class_variable_type_declaration",
        "enum_member_assigned_value",
    },
    "rejected": {
        "missing_class_name",
        "missing_superclass_path",
        "missing_enum_base_path",
        "missing_owned_end",
        "nested_require",
        "bare_class_variable",
        "missing_class_variable_initializer",
        "digit_start_class_variable",
    },
}

ORACLE_ADAPTER = r'''require "json"
require "compiler/crystal/syntax"

def emit_type_name(json : JSON::Builder, node : Crystal::ASTNode) : Nil
  path = node.as?(Crystal::Path)
  raise "oracle function type is outside the parser adapter" unless path
  name = path.not_nil!.single_name?
  raise "oracle function type is outside the parser adapter" unless name
  json.object do
    json.field "kind", "TypeName"
    json.field "value", name.not_nil!
  end
end

def emit_function_body(json : JSON::Builder, node : Crystal::ASTNode, profile : String) : Nil
  case node
  when Crystal::Nop
    emit_node(json, node, profile)
  when Crystal::Expressions
    case node.expressions.size
    when 0
      json.object { json.field "kind", "Nop" }
    when 1
      emit_node(json, node.expressions.first, profile)
    else
      emit_node(json, node, profile)
    end
  else
    emit_node(json, node, profile)
  end
end

def emit_nominal_path_fields(json : JSON::Builder, node : Crystal::Path) : Nil
  json.field "kind", "Path"
  json.field "absolute", node.global?
  json.field "segments" do
    json.array do
      node.names.each do |name|
        json.object do
          json.field "kind", "PathSegment"
          json.field "name", name
        end
      end
    end
  end
end

def emit_nominal_path(json : JSON::Builder, node : Crystal::Path) : Nil
  json.object { emit_nominal_path_fields(json, node) }
end

def emit_nominal_type_parameters(json : JSON::Builder, names : Array(String)?, splat_index : Int32?) : Nil
  raise "pinned generic splat parameter is outside the nominal adapter" if splat_index
  unless names
    json.null
    return
  end
  parameters = names.not_nil!
  raise "empty pinned generic parameter list is outside the nominal adapter" if parameters.empty?
  json.object do
    json.field "kind", "TypeParameterList"
    json.field "parameters" do
      json.array { parameters.each { |name| json.string(name) } }
    end
  end
end

def emit_nominal_body(json : JSON::Builder, node : Crystal::ASTNode, profile : String) : Nil
  json.object do
    json.field "kind", "NominalBody"
    json.field "declarations" do
      json.array do
        case node
        when Crystal::Nop
        when Crystal::Expressions
          unless node.keyword.none?
            raise "pinned nominal body has a non-empty Expressions keyword"
          end
          node.expressions.each do |child|
            unless child.is_a?(Crystal::ModuleDef) || child.is_a?(Crystal::ClassDef) ||
                   child.is_a?(Crystal::EnumDef) || child.is_a?(Crystal::VisibilityModifier) ||
                   (profile == "nominal-declarations" &&
                    (child.is_a?(Crystal::Def) || child.is_a?(Crystal::TypeDeclaration) || child.is_a?(Crystal::OpAssign)))
              raise "pinned nominal body contains syntax outside the nominal adapter: #{child.class}"
            end
            emit_node(json, child, profile)
          end
        else
          unless node.is_a?(Crystal::ModuleDef) || node.is_a?(Crystal::ClassDef) ||
                 node.is_a?(Crystal::EnumDef) || node.is_a?(Crystal::VisibilityModifier) ||
                 (profile == "nominal-declarations" &&
                  (node.is_a?(Crystal::Def) || node.is_a?(Crystal::TypeDeclaration) || node.is_a?(Crystal::OpAssign)))
            raise "pinned nominal body contains syntax outside the nominal adapter: #{node.class}"
          end
          emit_node(json, node, profile)
        end
      end
    end
  end
end

def emit_enum_body(json : JSON::Builder, members : Array(Crystal::ASTNode)) : Nil
  json.object do
    json.field "kind", "EnumBody"
    json.field "members" do
      json.array do
        members.each do |member_node|
          member = member_node.as?(Crystal::Arg)
          raise "pinned enum member is not a plain Arg" unless member
          unless member.not_nil!.external_name == member.not_nil!.name &&
                 member.not_nil!.default_value.nil? && member.not_nil!.restriction.nil? &&
                 member.not_nil!.parsed_annotations.nil?
            raise "pinned enum member has an initializer or metadata outside the nominal adapter"
          end
          json.string(member.not_nil!.name)
        end
      end
    end
  end
end

def emit_node(json : JSON::Builder, node : Crystal::ASTNode, profile : String = "core") : Nil
  function_profile = profile == "functions"
  source_unit_profile = profile == "source-unit"
  nominal_profile = profile == "nominal-declarations"
  string_require_profile = source_unit_profile || nominal_profile
  call_form_profile = function_profile || source_unit_profile || nominal_profile
  json.object do
    case node
    when Crystal::Nop
      json.field "kind", "Nop"
    when Crystal::Expressions
      unless node.keyword.none? || node.keyword.paren?
        raise "oracle Expressions keyword is outside the parser adapter: #{node.keyword}"
      end
      json.field "kind", "Expressions"
      json.field "paren", node.keyword.paren?
      json.field "children" do
        json.array { node.expressions.each { |child| emit_node(json, child, profile) } }
      end
    when Crystal::Def
      unless (function_profile || nominal_profile) && node.receiver.nil? && node.block_arg.nil? && node.double_splat.nil? &&
             !node.macro_def? && node.visibility == Crystal::Visibility::Public &&
             (nominal_profile || !node.return_type.nil?)
        raise "oracle Def has syntax not represented by the function/nominal parser adapter"
      end
      json.field "kind", "FunctionDef"
      json.field "name", node.name
      json.field "args" do
        json.array do
          node.args.each do |argument|
            unless argument.default_value.nil? && argument.parsed_annotations.nil? && !argument.restriction.nil?
              raise "oracle Arg has syntax not represented by the function parser adapter"
            end
            json.object do
              json.field "name", argument.name
              json.field "restriction" do
                emit_type_name(json, argument.restriction.not_nil!)
              end
            end
          end
        end
      end
      json.field "body" do
        emit_function_body(json, node.body, profile)
      end
      json.field "return_type" do
        if return_type = node.return_type
          emit_type_name(json, return_type)
        else
          json.null
        end
      end
    when Crystal::NumberLiteral
      json.field "kind", "NumberLiteral"
      json.field "value", node.value
      json.field "numeric_kind", node.kind.to_s
    when Crystal::StringLiteral
      raise "oracle StringLiteral is outside the source-unit/nominal adapter" unless string_require_profile
      json.field "kind", "StringLiteral"
      json.field "value", node.value
    when Crystal::Require
      raise "oracle Require is outside the source-unit/nominal adapter" unless string_require_profile
      json.field "kind", "Require"
      json.field "value", node.string
    when Crystal::Path
      raise "oracle Path is outside the nominal adapter" unless nominal_profile
      emit_nominal_path_fields(json, node)
    when Crystal::TypeDeclaration
      raise "oracle TypeDeclaration is outside the nominal adapter" unless nominal_profile
      unless node.doc.nil? && node.value.nil? &&
             (node.var.is_a?(Crystal::Var) || node.var.is_a?(Crystal::InstanceVar)) &&
             node.declared_type.is_a?(Crystal::Path) && node.declared_type.as(Crystal::Path).single_name?
        raise "oracle TypeDeclaration has syntax outside the nominal adapter"
      end
      json.field "kind", "TypeDeclaration"
      json.field "var" do
        emit_node(json, node.var, profile)
      end
      json.field "declared_type" do
        emit_type_name(json, node.declared_type)
      end
    when Crystal::InstanceVar
      raise "oracle InstanceVar is outside the nominal adapter" unless nominal_profile
      json.field "kind", "InstanceVariable"
      json.field "name", node.name
    when Crystal::ClassVar
      raise "oracle ClassVar is outside the nominal adapter" unless nominal_profile
      json.field "kind", "ClassVariable"
      json.field "name", node.name
    when Crystal::ClassDef
      raise "oracle ClassDef is outside the nominal adapter" unless nominal_profile
      superclass = node.superclass
      if superclass && !superclass.is_a?(Crystal::Path)
        raise "oracle ClassDef superclass is outside the nominal adapter: #{superclass.class}"
      end
      json.field "kind", "ClassDef"
      json.field "name" do
        emit_nominal_path(json, node.name)
      end
      json.field "type_parameters" do
        emit_nominal_type_parameters(json, node.type_vars, node.splat_index)
      end
      json.field "superclass" do
        if parent = superclass
          emit_nominal_path(json, parent.as(Crystal::Path))
        else
          json.null
        end
      end
      json.field "is_struct", node.struct?
      json.field "is_abstract", node.abstract?
      json.field "body" do
        emit_nominal_body(json, node.body, profile)
      end
    when Crystal::ModuleDef
      raise "oracle ModuleDef is outside the nominal adapter" unless nominal_profile
      json.field "kind", "ModuleDef"
      json.field "name" do
        emit_nominal_path(json, node.name)
      end
      json.field "type_parameters" do
        emit_nominal_type_parameters(json, node.type_vars, node.splat_index)
      end
      json.field "body" do
        emit_nominal_body(json, node.body, profile)
      end
    when Crystal::EnumDef
      raise "oracle EnumDef is outside the nominal adapter" unless nominal_profile
      base = node.base_type
      if base && !base.is_a?(Crystal::Path)
        raise "oracle EnumDef base is outside the nominal adapter: #{base.class}"
      end
      json.field "kind", "EnumDef"
      json.field "name" do
        emit_nominal_path(json, node.name)
      end
      json.field "base" do
        if enum_base = base
          emit_nominal_path(json, enum_base.as(Crystal::Path))
        else
          json.null
        end
      end
      json.field "body" do
        emit_enum_body(json, node.members)
      end
    when Crystal::VisibilityModifier
      raise "oracle VisibilityModifier is outside the nominal adapter" unless nominal_profile
      visibility = case node.modifier
                   when Crystal::Visibility::Private   then "Private"
                   when Crystal::Visibility::Protected then "Protected"
                   else
                     raise "oracle visibility is outside the nominal adapter: #{node.modifier}"
                   end
      json.field "kind", "VisibilityModifier"
      json.field "visibility", visibility
      json.field "declaration" do
        emit_node(json, node.exp, profile)
      end
    when Crystal::BoolLiteral
      json.field "kind", "BoolLiteral"
      json.field "value", node.value
    when Crystal::Var
      json.field "kind", "Var"
      json.field "name", node.name
    when Crystal::Call
      unless node.block.nil? && node.block_arg.nil? && node.named_args.nil? &&
             !node.global? && !node.expansion? && !node.args_in_brackets? &&
             node.doc.nil? && node.visibility == Crystal::Visibility::Public &&
             (call_form_profile || !node.has_parentheses?)
        raise "oracle Call has syntax not represented by the parser adapter"
      end
      json.field "kind", "Call"
      json.field "name", node.name
      if call_form_profile
        json.field "form", if node.obj
          "Operator"
        elsif node.has_parentheses?
          "ParenthesizedDirect"
        else
          "Implicit"
        end
      end
      json.field "receiver" do
        if receiver = node.obj
          emit_node(json, receiver, profile)
        else
          json.null
        end
      end
      json.field "args" do
        json.array { node.args.each { |argument| emit_node(json, argument, profile) } }
      end
    when Crystal::Assign
      json.field "kind", "Assign"
      json.field "target" do
        emit_node(json, node.target, profile)
      end
      json.field "value" do
        emit_node(json, node.value, profile)
      end
    when Crystal::OpAssign
      raise "oracle OpAssign is outside the nominal profile" unless nominal_profile
      unless node.target.is_a?(Crystal::ClassVar) && node.op.in?("+", "-", "*")
        raise "oracle OpAssign target/operator is outside the nominal adapter"
      end
      json.field "kind", "OpAssign"
      json.field "op", node.op
      json.field "target" do
        emit_node(json, node.target, profile)
      end
      json.field "value" do
        emit_node(json, node.value, profile)
      end
    when Crystal::If
      unless !node.ternary?
        raise "oracle If syntax is outside the parser adapter"
      end
      json.field "kind", "If"
      json.field "condition" do
        emit_node(json, node.cond, profile)
      end
      json.field "then" do
        emit_node(json, node.then, profile)
      end
      json.field "else" do
        emit_node(json, node.else, profile)
      end
    when Crystal::While
      json.field "kind", "While"
      json.field "condition" do
        emit_node(json, node.cond, profile)
      end
      json.field "body" do
        emit_node(json, node.body, profile)
      end
    else
      raise "oracle adapter encountered an unhandled AST node: #{node.class}"
    end
  end
end

def diagnostic_byte_offset(source : String, line_number : Int32, column_number : Int32) : Int32
  raise "oracle diagnostic line must be positive" if line_number < 1
  raise "oracle diagnostic column must be positive" if column_number < 1
  bytes = source.to_slice
  cursor = 0
  line = 1
  while line < line_number
    while cursor < bytes.size && bytes[cursor] != 0x0a_u8
      cursor += 1
    end
    raise "oracle diagnostic line is outside fixture source" if cursor >= bytes.size
    cursor += 1
    line += 1
  end
  line_start = cursor
  line_end = line_start
  while line_end < bytes.size && bytes[line_end] != 0x0a_u8
    line_end += 1
  end
  offset = line_start
  remaining_characters = column_number - 1
  while offset < line_end && remaining_characters > 0
    byte = bytes[offset]
    offset += 1
    remaining_characters -= 1 if byte < 0x80_u8 || byte >= 0xc0_u8
  end
  raise "oracle diagnostic column is outside fixture line" if remaining_characters > 0
  offset
end

fixture = JSON.parse(File.read(ARGV[0]))
profile = ARGV[1]? || "core"
function_profile = profile == "functions"
output = JSON.build do |json|
  json.object do
    json.field "cases" do
      json.array do
        fixture["cases"].as_a.each do |row|
          expectation = row["expectation"].as_s
          next unless expectation.in?("oracle", "rejected", "unsupported", "budget-exceeded")

          name = row["name"].as_s
          source = function_profile ? row["source_parts"].as_a.map { |part| part["source"].as_s }.join : row["source"].as_s
          begin
            node = Crystal::Parser.parse(source)
            json.object do
              json.field "name", name
              json.field "status", "Complete"
              json.field "ast" do
                if expectation == "oracle"
                  emit_node(json, node, profile)
                else
                  json.null
                end
              end
              json.field "diagnostic_anchor", nil
              json.field "diagnostic_size", nil
            end
          rescue error : Crystal::SyntaxException
            json.object do
              json.field "name", name
              json.field "status", "Rejected"
              json.field "ast", nil
              json.field "diagnostic_anchor", diagnostic_byte_offset(source, error.line_number, error.column_number)
              json.field "diagnostic_size", error.size
            end
          end
        end
      end
    end
  end
end

puts output
'''


def run(command: list[str], *, cwd: Path, env: dict[str, str]) -> str:
    result = subprocess.run(command, cwd=cwd, env=env, text=True, capture_output=True)
    if result.returncode:
        raise RuntimeError(
            f"command failed ({result.returncode}): {' '.join(command)}\n"
            f"stdout:\n{result.stdout}\nstderr:\n{result.stderr}"
        )
    return result.stdout


def named_rows(value: object, label: str) -> tuple[list[dict], dict[str, dict]]:
    if not isinstance(value, list):
        raise RuntimeError(f"{label} must be a list")
    rows: list[dict] = []
    by_name: dict[str, dict] = {}
    for row in value:
        if not isinstance(row, dict) or not isinstance(row.get("name"), str):
            raise RuntimeError(f"{label} contains a row without a string name")
        name = row["name"]
        if name in by_name:
            raise RuntimeError(f"{label} contains duplicate row name: {name}")
        rows.append(row)
        by_name[name] = row
    return rows, by_name


def function_source_parts(row: dict, label: str) -> str:
    if "source" in row:
        raise RuntimeError(f"{label}: function fixtures must not include a conflicting source field")
    parts = row.get("source_parts")
    if not isinstance(parts, list) or not parts:
        raise RuntimeError(f"{label}: source_parts must be a nonempty ordered list")
    joined: list[str] = []
    for index, part in enumerate(parts):
        if not isinstance(part, dict) or set(part) != {"role", "source"}:
            raise RuntimeError(f"{label}: source_parts[{index}] must contain only role and source")
        role = part.get("role")
        if not isinstance(role, str) or role not in {"definition", "main"} or not isinstance(part.get("source"), str):
            raise RuntimeError(f"{label}: source_parts[{index}] has an invalid role or source")
        joined.append(part["source"])
    source = "".join(joined)
    if len(source.encode("utf-8")) > MAX_FUNCTION_SOURCE_BYTES:
        raise RuntimeError(f"{label}: joined source exceeds {MAX_FUNCTION_SOURCE_BYTES} bytes")
    return source


def compare_source_span_fixture(
    *, fixture_path: Path, candidate_path: Path, crystal: Path, repository: Path, env: dict[str, str]
) -> int:
    fixture = json.loads(fixture_path.read_text())
    if not isinstance(fixture, dict) or fixture.get("schema") != 1 or fixture.get("profile") != "source-span":
        raise RuntimeError("source-span fixture must use schema 1 and profile source-span")
    if set(fixture) != {"schema", "profile", "source_sha256", "source", "pin"}:
        raise RuntimeError("source-span fixture contains unexpected top-level fields")
    if not isinstance(fixture.get("source"), str) or len(fixture["source"].encode("utf-8")) > MAX_SOURCE_SPAN_BYTES:
        raise RuntimeError(f"source-span source must be UTF-8 text of at most {MAX_SOURCE_SPAN_BYTES} bytes")

    runner_path = Path(__file__).resolve().with_name("compare_native_slice.py")
    runner_spec = importlib.util.spec_from_file_location("source_span_bounded_runner", runner_path)
    if runner_spec is None or runner_spec.loader is None:
        raise RuntimeError("could not load the bounded subprocess runner")
    runner = importlib.util.module_from_spec(runner_spec)
    runner_spec.loader.exec_module(runner)

    normalizer_path = Path(__file__).resolve().with_name("source_span_pin_normalizer.py")
    normalizer_spec = importlib.util.spec_from_file_location("source_span_pin_normalizer", normalizer_path)
    if normalizer_spec is None or normalizer_spec.loader is None:
        raise RuntimeError("could not load the source-span normalizer")
    normalizer = importlib.util.module_from_spec(normalizer_spec)
    sys.modules[normalizer_spec.name] = normalizer
    normalizer_spec.loader.exec_module(normalizer)

    toolchain_manifest = json.loads((repository / "tools/native/toolchain-manifest.json").read_text())
    with tempfile.TemporaryDirectory(prefix="adamas-source-span-", dir="/private/tmp") as temporary:
        private_root = Path(temporary)
        cache = private_root / "cache"
        private_tmp = private_root / "tmp"
        cache.mkdir()
        private_tmp.mkdir()
        candidate_env = env.copy()
        candidate_env["CRYSTAL_PATH"] = f"{repository / 'src'}:{Path(__file__).resolve().parents[2] / '.cache' / 'oracle' / f'crystal-{PIN}' / 'source' / 'lib'}:{Path(__file__).resolve().parents[2] / '.cache' / 'oracle' / f'crystal-{PIN}' / 'source' / 'src'}"
        candidate_env["CRYSTAL_CACHE_DIR"] = str(cache)
        candidate_env["TMPDIR"] = str(private_tmp)
        candidate_env["SDKROOT"] = toolchain_manifest["sdk"]["path"]
        candidate_env["DEVELOPER_DIR"] = toolchain_manifest["sdk"]["developer_dir"]
        wire_path = private_root / "candidate-wire.json"
        command = [str(crystal), "run", str(candidate_path), "--", str(fixture_path), str(wire_path)]
        result = runner.run_bounded(command, cwd=repository, env=candidate_env, timeout=120, label="source-span-candidate-wire")
        if result.returncode:
            raise RuntimeError(
                f"source-span candidate serializer failed ({result.returncode})\n"
                f"stdout:\n{result.stdout}\nstderr:\n{result.stderr}"
            )
        comparison = normalizer.compare_files(wire_path, fixture_path)

    print(
        "parser source-span comparison passed: "
        f"{comparison['projected_node_count']} pin nodes; "
        f"{comparison['candidate_refs_seen']} candidate refs; "
        f"{len(comparison['derived'])} shorthand-derived assignments"
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--crystal", type=Path, required=True)
    parser.add_argument("--profile", choices=("core", "functions", "source-unit", "nominal-declarations", "source-span"))
    args = parser.parse_args()

    fixture_path = args.fixture.resolve()
    candidate_path = args.candidate.resolve()
    crystal = args.crystal.resolve()
    repository = Path(__file__).resolve().parents[2]
    manifest_path = repository / "tools/oracle/oracle-manifest.json"
    manifest = json.loads(manifest_path.read_text())
    if manifest["oracle"]["commit"] != PIN:
        raise RuntimeError(f"oracle manifest mismatch: expected {PIN}, found {manifest['oracle']['commit']}")
    source_root = repository / ".cache" / "oracle" / f"crystal-{PIN}" / "source"
    expected_crystal = source_root / ".build/crystal"
    if crystal != expected_crystal.resolve():
        raise RuntimeError(f"use the verified pinned compiler artifact at {expected_crystal}")
    run(
        [sys.executable, str(repository / "scripts/prepare_oracle.py"), "--verify", "--manifest", str(manifest_path)],
        cwd=repository,
        env=os.environ,
    )

    env = os.environ.copy()
    env["CRYSTAL_PATH"] = f"{source_root / 'lib'}:{source_root / 'src'}"
    env.setdefault("CRYSTAL_CACHE_DIR", "/tmp/adamas-parser-slice-compare-cache")

    fixture = json.loads(fixture_path.read_text())
    if not isinstance(fixture, dict) or fixture.get("schema") != 1:
        raise RuntimeError("fixture schema must be 1")
    fixture_profile = fixture.get("profile")
    profile = args.profile or fixture_profile or "core"
    if profile == "core":
        if "profile" in fixture:
            raise RuntimeError("the core parser fixture must not declare a separate profile")
    elif fixture_profile != profile:
        if profile == "functions":
            raise RuntimeError("function parser fixture must declare profile functions")
        if profile == "source-unit":
            raise RuntimeError("source-unit parser fixture must declare profile source-unit")
        if profile == "nominal-declarations":
            raise RuntimeError("nominal parser fixture must declare profile nominal-declarations")
        raise RuntimeError("source-span parser fixture must declare profile source-span")
    if profile == "source-span":
        return compare_source_span_fixture(
            fixture_path=fixture_path,
            candidate_path=candidate_path,
            crystal=crystal,
            repository=repository,
            env=env,
        )
    if profile not in {"core", "functions", "source-unit", "nominal-declarations", "source-span"}:
        raise RuntimeError(f"unknown parser fixture profile: {profile}")
    fixture_rows, fixture_cases = named_rows(fixture.get("cases"), "fixture cases")
    if profile == "functions" and not 1 <= len(fixture_rows) <= MAX_FUNCTION_FIXTURES:
        raise RuntimeError(f"function parser fixtures must contain 1..{MAX_FUNCTION_FIXTURES} rows")
    if profile == "source-unit" and not 1 <= len(fixture_rows) <= MAX_SOURCE_UNIT_FIXTURES:
        raise RuntimeError(f"source-unit parser fixtures must contain 1..{MAX_SOURCE_UNIT_FIXTURES} rows")
    if profile == "nominal-declarations":
        if set(fixture) != {"schema", "profile", "cases"}:
            raise RuntimeError("nominal parser fixture must contain only schema, profile, and cases")
        if not 1 <= len(fixture_rows) <= MAX_NOMINAL_FIXTURES:
            raise RuntimeError(f"nominal parser fixtures must contain 1..{MAX_NOMINAL_FIXTURES} rows")
        actual_by_expectation = {
            expectation: {row["name"] for row in fixture_rows if row.get("expectation") == expectation}
            for expectation in NOMINAL_EXPECTATIONS
        }
        if actual_by_expectation != NOMINAL_EXPECTATIONS:
            raise RuntimeError("nominal parser fixture IDs and oracle/unsupported/rejected partition must match the admitted 34-row corpus")
    expected_status = {
        "oracle": "Complete",
        "rejected": "Rejected",
        "unsupported": "Unsupported",
        "budget-exceeded": "BudgetExceeded",
    }
    for row in fixture_rows:
        if profile == "functions":
            valid_source = bool(function_source_parts(row, row["name"]))
        else:
            valid_source = isinstance(row.get("source"), str) and "source_parts" not in row
            if valid_source and profile in {"source-unit", "nominal-declarations"}:
                valid_source = set(row) == {"name", "source", "expectation"}
            if valid_source and profile == "nominal-declarations":
                valid_source = len(row["source"].encode("utf-8")) <= MAX_NOMINAL_SOURCE_BYTES
        if not valid_source or row.get("expectation") not in expected_status:
            raise RuntimeError(f"invalid fixture row: {row['name']}")
    oracle_names = {
        row["name"] for row in fixture_rows
        if row["expectation"] in {"oracle", "rejected", "unsupported", "budget-exceeded"}
    }

    candidate_output = run(
        [str(crystal), "run", str(candidate_path), "--", str(fixture_path), profile],
        cwd=repository,
        env=env,
    )
    candidate_document = json.loads(candidate_output)
    if not isinstance(candidate_document, dict) or candidate_document.get("schema") != 1 or candidate_document.get("candidate") != "AdamasV2":
        raise RuntimeError("candidate output must identify schema 1 and AdamasV2")
    candidate_rows, candidate_cases = named_rows(candidate_document.get("cases"), "candidate cases")
    if set(candidate_cases) != set(fixture_cases):
        raise RuntimeError("candidate row names do not exactly match fixture row names")

    with tempfile.TemporaryDirectory(prefix="adamas-parser-oracle-") as temporary:
        adapter = Path(temporary) / "parser_slice_oracle.cr"
        adapter.write_text(ORACLE_ADAPTER)
        oracle_output = run(
            [str(crystal), "run", str(adapter), "--", str(fixture_path), profile],
            cwd=repository,
            env=env,
        )
        oracle_document = json.loads(oracle_output)
        if not isinstance(oracle_document, dict):
            raise RuntimeError("oracle output must be an object")
        oracle_rows, oracle_case_rows = named_rows(oracle_document.get("cases"), "oracle cases")
        if set(oracle_case_rows) != oracle_names:
            raise RuntimeError("oracle row names do not exactly match fixture oracle rows")
        oracle_cases = oracle_case_rows

    failures = []
    for row in fixture_rows:
        name = row["name"]
        expectation = row["expectation"]
        actual = candidate_cases.get(name)
        if actual is None:
            failures.append(f"{name}: candidate result is missing")
            continue
        status = expected_status[expectation]
        if actual["status"] != status:
            failures.append(f"{name}: expected {status}, got {actual['status']}")
            continue
        if expectation == "oracle" and actual["ast"] != oracle_cases[name]["ast"]:
            failures.append(
                f"{name}: AST mismatch\n  candidate={json.dumps(actual['ast'], ensure_ascii=False)}"
                f"\n  oracle={json.dumps(oracle_cases[name]['ast'], ensure_ascii=False)}"
            )
        if expectation == "rejected":
            oracle_case = oracle_cases[name]
            if oracle_case["status"] != "Rejected":
                failures.append(f"{name}: fixture expects rejection but pinned parser accepted it")
                continue
            issue_range = actual.get("issue_range")
            if not isinstance(issue_range, list) or len(issue_range) != 2:
                failures.append(f"{name}: rejected result has no byte issue range")
                continue
            if profile in {"source-unit", "nominal-declarations"}:
                source_length = len(row["source"].encode("utf-8"))
                if any(not isinstance(value, int) or isinstance(value, bool) for value in issue_range):
                    failures.append(f"{name}: rejected result has a non-integer byte issue range")
                elif not 0 <= issue_range[0] <= issue_range[1] <= source_length:
                    failures.append(f"{name}: rejected result has a byte issue range outside its source revision")
            elif issue_range[0] != oracle_case["diagnostic_anchor"]:
                failures.append(
                    f"{name}: diagnostic starts at byte {issue_range[0]}, "
                    f"pinned parser anchors at byte {oracle_case['diagnostic_anchor']}"
                )
            elif oracle_case["diagnostic_size"] is not None and issue_range[1] - issue_range[0] != oracle_case["diagnostic_size"]:
                failures.append(
                    f"{name}: diagnostic width {issue_range[1] - issue_range[0]}, "
                    f"pinned parser reports size {oracle_case['diagnostic_size']}"
                )
        if expectation in {"unsupported", "budget-exceeded"} and oracle_cases[name]["status"] != "Complete":
            failures.append(f"{name}: candidate marks unsupported syntax, but pinned parser rejected it")
        if profile in {"source-unit", "nominal-declarations"} and expectation == "unsupported":
            issue_range = actual.get("issue_range")
            source_length = len(row["source"].encode("utf-8"))
            if not isinstance(issue_range, list) or len(issue_range) != 2:
                failures.append(f"{name}: unsupported result has no byte issue range")
            elif any(not isinstance(value, int) or isinstance(value, bool) for value in issue_range):
                failures.append(f"{name}: unsupported result has a non-integer byte issue range")
            elif not 0 <= issue_range[0] <= issue_range[1] <= source_length:
                failures.append(f"{name}: unsupported result has a byte issue range outside its source revision")
        if expectation != "oracle" and actual["ast"] is not None:
            failures.append(f"{name}: non-complete result exposed an AST")

    if failures:
        print("parser slice comparison failed:")
        print("\n".join(f"- {failure}" for failure in failures))
        return 1
    ast_comparisons = sum(row["expectation"] == "oracle" for row in fixture_rows)
    if profile == "source-unit":
        summary = "parser source-unit comparison passed"
    elif profile == "nominal-declarations":
        summary = "parser nominal-declarations comparison passed"
    else:
        summary = "parser slice comparison passed"
    print(
        f"{summary}: {len(fixture_rows)} rows; "
        f"{len(oracle_cases)} pinned parse checks; {ast_comparisons} AST comparisons"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
