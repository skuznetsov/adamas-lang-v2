#!/usr/bin/env python3
"""Compare bounded Adamas parser fixtures with the pinned Crystal AST."""

from __future__ import annotations

import argparse
import hashlib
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
        "qualified_function_type",
        "union_function_type",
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
        "method_receiver_block_assignment_rhs",
        "method_block_empty_body",
        "method_block_same_line_body",
        "method_block_nested_scope_matrix",
        "method_block_chained_receiver_body",
        "method_block_parenthesized_body",
        "method_block_class_variable_compound_assignment",
    },
    "unsupported": {
        "public_enum",
        "space_before_path_separator",
        "generic_superclass_application",
        "generic_function_type",
        "qualified_expression",
        "class_variable_type_declaration",
        "enum_member_assigned_value",
        "method_block_postfix_continuation",
        "method_block_operator_continuation",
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

GENERIC_NOMINAL_EXPECTATIONS = {
    "oracle": {
        "parameter_array_string",
        "result_array_string",
        "nested_hash_array",
        "nilable_generic_suffix",
        "generic_with_nilable_argument",
        "qualified_generic_base",
        "global_generic_base",
        "multiple_positional_arguments",
        "trailing_argument_comma",
        "comment_and_newline_in_arguments",
        "ordinary_expression_call_control",
        "generic_declaration_header_control",
    },
    "unsupported": {
        "empty_argument_list",
        "union_after_generic_guard",
        "grouped_type_argument_guard",
        "generic_superclass_guard",
        "ivar_type_caller",
        "getter_type_caller",
        "nilable_cast_target_caller",
        "self_generic_argument_receiver_free_method",
        "named_type_arguments_guard",
        "numeric_type_argument_guard",
    },
    "rejected": {
        "type_splat_guard",
        "missing_close_rejected_candidate",
        "leading_empty_argument_candidate",
        "doubled_argument_comma_candidate",
        "trailing_token_after_application_candidate",
    },
}

GENERIC_NOMINAL_V2_EXPECTATIONS = {
    "oracle": GENERIC_NOMINAL_EXPECTATIONS["oracle"] | {
        "ivar_type_caller", "getter_type_caller",
        "class_field_array", "class_getter_array",
        "module_field_nested_qualified_nullable", "module_getter_array",
        "struct_field_array", "struct_getter_array",
        "abstract_class_field_array", "abstract_class_getter_array",
    },
    "unsupported": (GENERIC_NOMINAL_EXPECTATIONS["unsupported"] - {"ivar_type_caller", "getter_type_caller"}) | {
        "private_getter_visibility_control", "ivar_parameter_control",
        "receiver_result_control", "function_parameter_control",
    },
    "rejected": GENERIC_NOMINAL_EXPECTATIONS["rejected"],
}

V2_OWNER_MIXED_MEMBER_CONTROL_NAME = "generic_owner_getter_mixed_member_control"
V2_OWNER_MIXED_MEMBER_CONTROL_SOURCE = (
    "class Box\n"
    "  getter items : Array(NodeRef)\n"
    "  def take(value)\n"
    "    factory(1)\n"
    "  end\n"
    "end\n"
)

ORACLE_ADAPTER = r'''require "json"
require "compiler/crystal/syntax"

def same_source_location?(left : Crystal::Location?, right : Crystal::Location?) : Bool
  return false unless left && right
  left.line_number == right.line_number && left.column_number == right.column_number && left.filename.to_s == right.filename.to_s
end

def nilable_type_operand(node : Crystal::ASTNode) : Crystal::ASTNode?
  union = node.as?(Crystal::Union)
  return nil unless union && !union.parens? && !union.singleton? && union.types.size == 2
  operand, nil_node = union.types
  nil_path = nil_node.as?(Crystal::Path)
  return nil unless nil_path && nil_path.global? && nil_path.names == ["Nil"]
  return nil unless same_source_location?(nil_path.location, operand.location) &&
                     same_source_location?(nil_path.end_location, operand.end_location)
  operand
end

private module ParserSliceOracleOptions
  @@nominal_type_schema = "legacy-v1"

  def self.nominal_type_schema : String
    @@nominal_type_schema
  end

  def self.nominal_type_schema=(value : String) : String
    @@nominal_type_schema = value
  end
end

def emit_type_name(
  json : JSON::Builder,
  node : Crystal::ASTNode,
  profile : String,
  allow_generic : Bool = false,
  allow_self : Bool = true,
  allow_function_union : Bool = false,
) : Nil
  if path = node.as?(Crystal::Path)
    if name = path.single_name?
      unless path.global?
        json.object do
          json.field "kind", "TypeName"
          json.field "value", name
        end
        return
      end
    end
    json.object { emit_nominal_path_fields(json, path) }
  elsif operand = nilable_type_operand(node)
    json.object do
      json.field "kind", "NilableType"
      json.field "child" do
        emit_type_name(json, operand, profile, allow_generic: allow_generic, allow_self: allow_self)
      end
    end
  elsif union = node.as?(Crystal::Union)
    unless allow_function_union && !union.parens? && !union.singleton? &&
           union.types.size >= 2 && union.types.all? { |type| type.is_a?(Crystal::Path) }
      raise "oracle Union is outside the root FunctionDef parameter Path union adapter"
    end
    json.object do
      json.field "kind", "UnionType"
      json.field "types" do
        json.array { union.types.each { |type| emit_type_name(json, type, profile) } }
      end
    end
  elsif generic = node.as?(Crystal::Generic)
    unless profile == "nominal-declarations" && allow_generic &&
           ParserSliceOracleOptions.nominal_type_schema.in?("generic-types-v1", "generic-types-v2")
      raise "oracle Generic is outside the selected nominal method/owner type adapter"
    end
    unless generic.name.is_a?(Crystal::Path) && !generic.type_vars.empty? &&
           generic.suffix.none? && generic.named_args.nil?
      raise "oracle Generic has unsupported name, arguments, named arguments, or suffix"
    end
    json.object do
      json.field "kind", "GenericType"
      json.field "base" do
        emit_type_name(json, generic.name, profile, allow_generic: false, allow_self: false)
      end
      json.field "arguments" do
        json.array do
          generic.type_vars.each do |argument|
            emit_type_name(json, argument, profile, allow_generic: true, allow_self: false)
          end
        end
      end
    end
  elsif node.is_a?(Crystal::Self) && profile == "nominal-declarations" && allow_self
    json.object { json.field "kind", "SelfType" }
  else
    raise "oracle function type is outside the Path/NilableType parser adapter"
  end
end

def emit_function_body(json : JSON::Builder, node : Crystal::ASTNode, profile : String, source : String) : Nil
  case node
  when Crystal::Nop
    emit_node(json, node, profile, source)
  when Crystal::Expressions
    case node.expressions.size
    when 0
      json.object { json.field "kind", "Nop" }
    when 1
      emit_node(json, node.expressions.first, profile, source)
    else
      emit_node(json, node, profile, source)
    end
  else
    emit_node(json, node, profile, source)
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

def emit_nominal_nil_predicate(json : JSON::Builder, node : Crystal::IsA, profile : String, source : String) : Nil
  raise "oracle IsA is outside the nominal expression adapter" unless profile == "nominal-declarations"
  nil_path = node.const.as?(Crystal::Path)
  unless node.nil_check? && nil_path && nil_path.global? && nil_path.names == ["Nil"] &&
         nil_path.visibility == Crystal::Visibility::Public && nil_path.location.nil? &&
         nil_path.end_location.nil? && nil_path.name_location.nil?
    raise "oracle IsA is not the source-free global Nil predicate form"
  end
  json.field "kind", "NilPredicate"
  json.field "receiver" do
    emit_node(json, node.obj, profile, source)
  end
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

def direct_generic_field_declaration?(node : Crystal::ASTNode) : Bool
  return false unless ParserSliceOracleOptions.nominal_type_schema == "generic-types-v2"
  declaration = node.as?(Crystal::TypeDeclaration)
  !!declaration && declaration.not_nil!.var.is_a?(Crystal::InstanceVar) &&
    declaration.not_nil!.doc.nil? && declaration.not_nil!.value.nil?
end

def direct_generic_getter_call?(node : Crystal::ASTNode, source : String) : Bool
  return false unless ParserSliceOracleOptions.nominal_type_schema == "generic-types-v2"
  call = node.as?(Crystal::Call)
  return false unless call && call.not_nil!.name == "getter" && call.not_nil!.obj.nil? &&
                       call.not_nil!.args.size == 1 && call.not_nil!.block.nil? && call.not_nil!.block_arg.nil? &&
                       call.not_nil!.named_args.nil? && !call.not_nil!.global? && !call.not_nil!.expansion? &&
                       !call.not_nil!.args_in_brackets? && !call.not_nil!.has_parentheses? &&
                       call.not_nil!.doc.nil? && call.not_nil!.visibility == Crystal::Visibility::Public &&
                       call_form_name(call.not_nil!, source) == "Implicit"
  declaration = call.not_nil!.args.first.as?(Crystal::TypeDeclaration)
  !!declaration && declaration.not_nil!.var.is_a?(Crystal::Var) &&
    declaration.not_nil!.doc.nil? && declaration.not_nil!.value.nil?
end

def emit_nominal_body(json : JSON::Builder, node : Crystal::ASTNode, profile : String, source : String) : Nil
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
                   (child.is_a?(Crystal::Def) || child.is_a?(Crystal::TypeDeclaration) || child.is_a?(Crystal::OpAssign) ||
                   direct_generic_getter_call?(child, source)))
              raise "pinned nominal body contains syntax outside the nominal adapter: #{child.class}"
            end
            emit_node(
              json, child, profile, source,
              allow_generic_method_types: child.is_a?(Crystal::Def),
              allow_generic_owner_types: direct_generic_field_declaration?(child) || direct_generic_getter_call?(child, source),
            )
          end
        else
          unless node.is_a?(Crystal::ModuleDef) || node.is_a?(Crystal::ClassDef) ||
                 node.is_a?(Crystal::EnumDef) || node.is_a?(Crystal::VisibilityModifier) ||
                 (profile == "nominal-declarations" &&
                 (node.is_a?(Crystal::Def) || node.is_a?(Crystal::TypeDeclaration) || node.is_a?(Crystal::OpAssign) ||
                 direct_generic_getter_call?(node, source)))
            raise "pinned nominal body contains syntax outside the nominal adapter: #{node.class}"
          end
          emit_node(
            json, node, profile, source,
            allow_generic_method_types: node.is_a?(Crystal::Def),
            allow_generic_owner_types: direct_generic_field_declaration?(node) || direct_generic_getter_call?(node, source),
          )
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

def emit_source_range(json : JSON::Builder, start_byte : Int32, end_byte : Int32) : Nil
  json.array do
    json.number(start_byte)
    json.number(end_byte)
  end
end

def source_has_bytes?(source : String, start_byte : Int32, expected : String) : Bool
  bytes = source.to_slice
  expected_bytes = expected.to_slice
  return false if start_byte < 0 || start_byte + expected_bytes.size > bytes.size
  expected_bytes.each_with_index do |byte, index|
    return false unless bytes[start_byte + index] == byte
  end
  true
end

def required_location_byte_offset(source : String, location : Crystal::Location?) : Int32
  location = location || raise "pinned block projection omitted a source location"
  diagnostic_byte_offset(source, location.line_number, location.column_number)
end

def required_end_byte_offset(source : String, location : Crystal::Location?) : Int32
  last_byte = required_location_byte_offset(source, location)
  bytes = source.to_slice
  raise "pinned AST end location is outside fixture source" if last_byte >= bytes.size
  first = bytes[last_byte]
  width = if first < 0x80_u8
            1
          elsif (first & 0xe0_u8) == 0xc0_u8
            2
          elsif (first & 0xf0_u8) == 0xe0_u8
            3
          elsif (first & 0xf8_u8) == 0xf0_u8
            4
          else
            raise "pinned AST end location is not at a UTF-8 leading byte"
          end
  raise "pinned AST end location splits a UTF-8 scalar" if last_byte + width > bytes.size
  (1...width).each do |index|
    raise "pinned AST end location splits a UTF-8 scalar" unless (bytes[last_byte + index] & 0xc0_u8) == 0x80_u8
  end
  last_byte + width
end

def source_syntax_trivia_only?(source : String, start_byte : Int32, end_byte : Int32) : Bool
  return false if start_byte > end_byte
  bytes = source.to_slice
  return false if start_byte < 0 || end_byte > bytes.size
  cursor = start_byte
  while cursor < end_byte
    case bytes[cursor]
    when 0x20_u8, 0x09_u8, 0x0a_u8
      cursor += 1
    when 0x0d_u8
      return false if cursor + 1 >= end_byte || bytes[cursor + 1] != 0x0a_u8
      cursor += 2
    when 0x23_u8
      cursor += 1
      while cursor < end_byte && bytes[cursor] != 0x0a_u8
        cursor += 1
      end
    else
      return false
    end
  end
  true
end

def supported_operator_call?(node : Crystal::Call, source : String) : Bool
  name = node.name
  return false unless name.in?("+", "-", "*", "&", "<", "<=", ">", ">=", "==", "!=")
  operator_location = node.name_location
  return false unless operator_location
  operator_start = required_location_byte_offset(source, operator_location)
  operator_end = operator_start + name.bytesize
  return false unless source_has_bytes?(source, operator_start, name)
  receiver = node.obj
  return false unless receiver
  receiver_start = required_location_byte_offset(source, receiver.location)

  if node.args.empty?
    return false unless name.in?("+", "-")
    call_start = required_location_byte_offset(source, node.location)
    return call_start == operator_start && operator_end <= receiver_start &&
           source_syntax_trivia_only?(source, operator_end, receiver_start)
  end

  return false unless node.args.size == 1 && !node.has_parentheses?
  argument_start = required_location_byte_offset(source, node.args.first.location)
  receiver_end = required_end_byte_offset(source, receiver.end_location)
  receiver_end <= operator_start && operator_end <= argument_start &&
    source_syntax_trivia_only?(source, receiver_end, operator_start) &&
    source_syntax_trivia_only?(source, operator_end, argument_start)
end

def call_form_name(node : Crystal::Call, source : String, block_receiver : Bool = false) : String
  return "Receiver" if block_receiver
  if node.name.in?("+", "-", "*", "&", "<", "<=", ">", ">=", "==", "!=")
    raise "oracle operator Call is outside the candidate's supported source forms" unless supported_operator_call?(node, source)
    return "Operator"
  end
  if node.obj
    if node.has_parentheses?
      "ReceiverParenthesized"
    else
      raise "oracle receiver Call has unsupported unparenthesized arguments" unless node.args.empty?
      "Receiver"
    end
  elsif node.has_parentheses?
    "ParenthesizedDirect"
  else
    "Implicit"
  end
end

def block_end_source_range(source : String, block : Crystal::Block) : Tuple(Int32, Int32)
  last_byte = required_location_byte_offset(source, block.end_location)
  start_byte = last_byte - 2
  unless source_has_bytes?(source, start_byte, "end")
    raise "pinned Crystal::Block end location does not identify its exact end keyword"
  end
  {start_byte, last_byte + 1}
end

def emit_block_body_children(json : JSON::Builder, block : Crystal::Block, profile : String, source : String) : Nil
  raise "pinned Crystal::Block parameters are outside the parser adapter" unless block.args.empty? && block.splat_index.nil? && block.unpacks.nil?
  body = block.body
  children = case body
             when Crystal::Nop
               [] of Crystal::ASTNode
             when Crystal::Expressions
               if body.keyword.paren?
                 unless body.expressions.size == 1
                   raise "pinned Crystal::Block parenthesized Expressions body must contain one expression"
                 end
                 [body] of Crystal::ASTNode
               elsif body.keyword.none? && body.expressions.size >= 2
                 body.expressions
               else
                 raise "pinned Crystal::Block Expressions body has an unsupported keyword or cardinality"
               end
             else
               [body] of Crystal::ASTNode
             end
  json.array { children.each { |child| emit_node(json, child, profile, source) } }
end

def emit_call_shape(json : JSON::Builder, node : Crystal::Call, profile : String, source : String, span : Tuple(Int32, Int32)? = nil, block_receiver : Bool = false, allow_generic_owner_types : Bool = false) : Nil
  function_profile = profile == "functions"
  source_unit_profile = profile == "source-unit"
  nominal_profile = profile == "nominal-declarations"
  call_form_profile = function_profile || source_unit_profile || nominal_profile
  valid_block_state = block_receiver ? !node.block.nil? : node.block.nil?
  unless valid_block_state && node.block_arg.nil? && node.named_args.nil? &&
         !node.global? && !node.expansion? && !node.args_in_brackets? &&
         node.doc.nil? && node.visibility == Crystal::Visibility::Public &&
         (call_form_profile || !node.has_parentheses?)
    raise "oracle Call has syntax not represented by the parser adapter"
  end
  json.object do
    json.field "kind", "Call"
    json.field "name", node.name
    if call_form_profile
      form = if allow_generic_owner_types && direct_generic_getter_call?(node, source)
               "ImplicitArguments"
             else
               call_form_name(node, source, block_receiver)
             end
      json.field "form", form
    end
    json.field "receiver" do
      if receiver = node.obj
        emit_node(json, receiver, profile, source)
      else
        json.null
      end
    end
    json.field "args" do
      json.array do
        node.args.each do |argument|
          emit_node(json, argument, profile, source, allow_generic_owner_types: allow_generic_owner_types)
        end
      end
    end
    if source_span = span
      json.field "span" do
        emit_source_range(json, source_span[0], source_span[1])
      end
    end
  end
end

def emit_call_with_block(json : JSON::Builder, node : Crystal::Call, profile : String, source : String) : Nil
  raise "pinned Call.block is outside the nominal-declarations profile" unless profile == "nominal-declarations"
  block = node.block || raise "pinned CallWithBlock projection lost its Crystal::Call.block"
  receiver = node.obj || raise "pinned block call must have a receiver"
  unless node.args.empty? && node.block_arg.nil? && node.named_args.nil? &&
         !node.global? && !node.expansion? && !node.args_in_brackets? &&
         node.doc.nil? && node.visibility == Crystal::Visibility::Public &&
         !node.has_parentheses? && node.name_location
    raise "pinned block call has syntax outside the receiver/no-argument adapter"
  end

  receiver_start = required_location_byte_offset(source, receiver.location)
  name_start = required_location_byte_offset(source, node.name_location)
  call_end = name_start + node.name.bytesize
  block_start = required_location_byte_offset(source, block.location)
  end_start, end_end = block_end_source_range(source, block)
  unless call_end <= block_start && block_start < end_start &&
         source_has_bytes?(source, name_start, node.name) &&
         source_has_bytes?(source, block_start, "do")
    raise "pinned receiver call, do, and end spans do not match source bytes"
  end
  call_span = {receiver_start, call_end}
  block_span = {block_start, end_end}
  wrapper_span = {receiver_start, end_end}
  json.object do
    json.field "kind", "CallWithBlock"
    json.field "span" do
      emit_source_range(json, wrapper_span[0], wrapper_span[1])
    end
    json.field "children" do
      json.array do
        emit_call_shape(json, node, profile, source, call_span, block_receiver: true)
        json.object do
          json.field "kind", "Block"
          json.field "span" do
            emit_source_range(json, block_span[0], block_span[1])
          end
          json.field "end_span" do
            emit_source_range(json, end_start, end_end)
          end
          json.field "children" do
            emit_block_body_children(json, block, profile, source)
          end
        end
      end
    end
  end
end

def emit_node(
  json : JSON::Builder,
  node : Crystal::ASTNode,
  profile : String = "core",
  source : String = "",
  allow_generic_method_types : Bool = false,
  allow_generic_owner_types : Bool = false,
  allow_root_function_parameter_union : Bool = false,
) : Nil
  function_profile = profile == "functions"
  source_unit_profile = profile == "source-unit"
  core_profile = profile == "core"
  nominal_profile = profile == "nominal-declarations"
  string_require_profile = source_unit_profile || nominal_profile
  call_form_profile = function_profile || source_unit_profile || nominal_profile
  if call = node.as?(Crystal::Call)
    if call.block
      emit_call_with_block(json, call, profile, source)
    else
      if allow_generic_owner_types && !direct_generic_getter_call?(call, source)
        raise "oracle generic owner Call must be a direct receiver-free typed getter"
      end
      emit_call_shape(
        json, call, profile, source,
        allow_generic_owner_types: allow_generic_owner_types,
      )
    end
    return
  end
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
        json.array do
          node.expressions.each do |child|
            direct_root_function = allow_root_function_parameter_union && node.keyword.none? && child.is_a?(Crystal::Def)
            emit_node(json, child, profile, source, allow_root_function_parameter_union: direct_root_function)
          end
        end
      end
    when Crystal::Def
      unless (function_profile || nominal_profile) && node.receiver.nil? && node.block_arg.nil? && node.double_splat.nil? &&
             node.splat_index.nil? && !node.macro_def? && node.visibility == Crystal::Visibility::Public &&
             (nominal_profile || !node.return_type.nil?)
        raise "oracle Def has syntax not represented by the function/nominal parser adapter"
      end
      json.field "kind", "FunctionDef"
      json.field "name", node.name
      json.field "args" do
        json.array do
          node.args.each do |argument|
            unless argument.parsed_annotations.nil? && argument.external_name == argument.name &&
                   (nominal_profile || !argument.restriction.nil?)
              raise "oracle Arg has syntax not represented by the parser adapter"
            end
            if argument.default_value && !nominal_profile
              raise "oracle function Arg default is outside the nominal typed-default adapter"
            end
            json.object do
              json.field "name", argument.name
              if default_value = argument.default_value
                json.field "default_value" do
                  emit_node(json, default_value, profile, source)
                end
              end
              if restriction = argument.restriction
                json.field "restriction" do
                  emit_type_name(
                    json, restriction, profile,
                    allow_generic: allow_generic_method_types,
                    allow_function_union: allow_root_function_parameter_union,
                  )
                end
              end
            end
          end
        end
      end
      json.field "body" do
        emit_function_body(json, node.body, profile, source)
      end
      json.field "return_type" do
        if return_type = node.return_type
          emit_type_name(json, return_type, profile, allow_generic: allow_generic_method_types)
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
    when Crystal::IsA
      emit_nominal_nil_predicate(json, node, profile, source)
    when Crystal::TypeDeclaration
      raise "oracle TypeDeclaration is outside the nominal adapter" unless nominal_profile
      unless node.doc.nil? && node.value.nil? &&
             (node.var.is_a?(Crystal::Var) || node.var.is_a?(Crystal::InstanceVar)) &&
             (node.declared_type.is_a?(Crystal::Path) || nilable_type_operand(node.declared_type) ||
              (allow_generic_owner_types && ParserSliceOracleOptions.nominal_type_schema == "generic-types-v2" &&
               node.declared_type.is_a?(Crystal::Generic)))
        raise "oracle TypeDeclaration has syntax outside the nominal adapter"
      end
      json.field "kind", "TypeDeclaration"
      json.field "var" do
        emit_node(json, node.var, profile, source)
      end
      json.field "declared_type" do
        emit_type_name(json, node.declared_type, profile, allow_generic: allow_generic_owner_types)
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
        emit_nominal_body(json, node.body, profile, source)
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
        emit_nominal_body(json, node.body, profile, source)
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
        emit_node(json, node.exp, profile, source)
      end
    when Crystal::BoolLiteral
      json.field "kind", "BoolLiteral"
      json.field "value", node.value
    when Crystal::NilLiteral
      raise "oracle NilLiteral is outside the nominal expression adapter" unless nominal_profile
      json.field "kind", "NilLiteral"
    when Crystal::Var
      json.field "kind", "Var"
      json.field "name", node.name
    when Crystal::Assign
      json.field "kind", "Assign"
      json.field "target" do
        emit_node(json, node.target, profile, source)
      end
      json.field "value" do
        emit_node(json, node.value, profile, source)
      end
    when Crystal::OpAssign
      raise "oracle OpAssign is outside the nominal profile" unless core_profile || nominal_profile
      target_allowed = (core_profile && node.target.is_a?(Crystal::Var)) ||
                       (nominal_profile && node.target.is_a?(Crystal::ClassVar))
      unless target_allowed && node.op.in?("+", "-", "*")
        raise "oracle OpAssign target/operator is outside the nominal adapter"
      end
      json.field "kind", "OpAssign"
      json.field "op", node.op
      json.field "target" do
        emit_node(json, node.target, profile, source)
      end
      json.field "value" do
        emit_node(json, node.value, profile, source)
      end
    when Crystal::If
      unless !node.ternary?
        raise "oracle If syntax is outside the parser adapter"
      end
      json.field "kind", "If"
      json.field "condition" do
        emit_node(json, node.cond, profile, source)
      end
      json.field "then" do
        emit_node(json, node.then, profile, source)
      end
      json.field "else" do
        emit_node(json, node.else, profile, source)
      end
    when Crystal::While
      json.field "kind", "While"
      json.field "condition" do
        emit_node(json, node.cond, profile, source)
      end
      json.field "body" do
        emit_node(json, node.body, profile, source)
      end
    when Crystal::And
      raise "oracle And is outside the nominal expression adapter" unless nominal_profile
      json.field "kind", "And"
      json.field "left" do
        emit_node(json, node.left, profile, source)
      end
      json.field "right" do
        emit_node(json, node.right, profile, source)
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
nominal_type_schema = ARGV[2]? || "legacy-v1"
unless nominal_type_schema.in?("legacy-v1", "generic-types-v1", "generic-types-v2")
  raise ArgumentError.new("unknown nominal type schema: #{nominal_type_schema}")
end
if profile != "nominal-declarations" && nominal_type_schema != "legacy-v1"
  raise ArgumentError.new("nominal type schema is only valid for the nominal-declarations profile")
end
ParserSliceOracleOptions.nominal_type_schema = nominal_type_schema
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
                  emit_node(json, node, profile, source, allow_root_function_parameter_union: true)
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
    *, fixture_path: Path, candidate_path: Path, crystal: Path, repository: Path, env: dict[str, str],
    def_field_schema: str, ast_field_schema: str, block_parameter_schema: str | None = None,
    block_ast_schema: str | None = None,
    source_root_require_prefix_schema: str | None = None,
    nominal_if_else_schema: str | None = None,
    elsif_chain_schema: str | None = None,
    assignment_rhs_if_schema: str | None = None,
    nominal_unless_else_schema: str | None = None,
    unary_not_schema: str | None = None,
    projection_profile: str | None = None,
    is_a_predicate_schema: str | None = None,
    ternary_expression_schema: str | None = None,
    empty_typed_hash_schema: str | None = None,
    empty_typed_array_schema: str | None = None,
    index_read_schema: str | None = None,
    visibility_multiline_signature_schema: str | None = None,
    method_ivar_generic_parameter_schema: str | None = None,
    union_type_schema: str | None = None,
    method_ivar_assignment_schema: str | None = None,
    raw_char_literal_schema: str | None = None,
    method_keyword_separator_schema: str | None = None,
    case_schema: str | None = None,
    generic_value_schema: str | None = None,
    candidate_wire_output: Path | None = None,
) -> int:
    fixture = json.loads(fixture_path.read_text())
    if (
        not isinstance(fixture, dict) or type(fixture.get("schema")) is not int
        or fixture.get("schema") != 1 or fixture.get("profile") != "source-span"
    ):
        raise RuntimeError("source-span fixture must use schema 1 and profile source-span")
    generic_path = Path(__file__).resolve().with_name("source_span_generic_value_projection.py")
    generic_spec = importlib.util.spec_from_file_location("source_span_generic_value_cli", generic_path)
    if generic_spec is None or generic_spec.loader is None:
        raise RuntimeError("could not load the GenericApplication selector validator")
    generic_projection = sys.modules.get(generic_spec.name)
    if generic_projection is None:
        generic_projection = importlib.util.module_from_spec(generic_spec)
        sys.modules[generic_spec.name] = generic_projection
        try:
            generic_spec.loader.exec_module(generic_projection)
        except BaseException:
            sys.modules.pop(generic_spec.name, None)
            raise
    try:
        generic_projection.validate_selector(
            generic_value_schema,
            profile="source-span",
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            other_selectors={
                "block_parameter_schema": block_parameter_schema,
                "block_ast_schema": block_ast_schema,
                "source_root_require_prefix_schema": source_root_require_prefix_schema,
                "nominal_if_else_schema": nominal_if_else_schema,
                "elsif_chain_schema": elsif_chain_schema,
                "assignment_rhs_if_schema": assignment_rhs_if_schema,
                "nominal_unless_else_schema": nominal_unless_else_schema,
                "unary_not_schema": unary_not_schema,
                "projection_profile": projection_profile,
                "is_a_predicate_schema": is_a_predicate_schema,
                "ternary_expression_schema": ternary_expression_schema,
                "empty_typed_hash_schema": empty_typed_hash_schema,
                "empty_typed_array_schema": empty_typed_array_schema,
                "index_read_schema": index_read_schema,
                "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                "union_type_schema": union_type_schema,
                "method_ivar_assignment_schema": method_ivar_assignment_schema,
                "raw_char_literal_schema": raw_char_literal_schema,
                "method_keyword_separator_schema": method_keyword_separator_schema,
                "case_schema": case_schema,
            },
        )
    except generic_projection.GenericValueProjectionError as error:
        raise RuntimeError(str(error)) from error
    if assignment_rhs_if_schema is not None:
        assignment_path = Path(__file__).resolve().with_name("source_span_assignment_rhs_if_projection.py")
        assignment_name = "source_span_assignment_rhs_if_cli"
        assignment_spec = importlib.util.spec_from_file_location(assignment_name, assignment_path)
        if assignment_spec is None or assignment_spec.loader is None:
            raise RuntimeError("could not load the assignment-RHS If selector validator")
        assignment_module = sys.modules.get(assignment_name)
        if assignment_module is None:
            assignment_module = importlib.util.module_from_spec(assignment_spec)
            sys.modules[assignment_name] = assignment_module
            try:
                assignment_spec.loader.exec_module(assignment_module)
            except BaseException:
                sys.modules.pop(assignment_name, None)
                raise
        try:
            assignment_module.validate_profile_tuple(
                selector=assignment_rhs_if_schema,
                profile=fixture["profile"],
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                other_selectors={
                    "block_parameter_schema": block_parameter_schema,
                    "block_ast_schema": block_ast_schema,
                    "source_root_require_prefix_schema": source_root_require_prefix_schema,
                    "nominal_if_else_schema": nominal_if_else_schema,
                    "elsif_chain_schema": elsif_chain_schema,
                    "nominal_unless_else_schema": nominal_unless_else_schema,
                    "unary_not_schema": unary_not_schema,
                    "projection_profile": projection_profile,
                    "is_a_predicate_schema": is_a_predicate_schema,
                    "ternary_expression_schema": ternary_expression_schema,
                    "empty_typed_hash_schema": empty_typed_hash_schema,
                    "empty_typed_array_schema": empty_typed_array_schema,
                    "index_read_schema": index_read_schema,
                    "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                    "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                    "union_type_schema": union_type_schema,
                    "method_ivar_assignment_schema": method_ivar_assignment_schema,
                    "raw_char_literal_schema": raw_char_literal_schema,
                    "method_keyword_separator_schema": method_keyword_separator_schema,
                    "case_schema": case_schema,
                },
            )
        except assignment_module.AssignmentRhsIfProjectionError as error:
            raise RuntimeError(str(error)) from error
    if elsif_chain_schema is not None:
        chain_path = Path(__file__).resolve().with_name("source_span_elsif_projection.py")
        chain_name = "source_span_elsif_projection_cli"
        chain_spec = importlib.util.spec_from_file_location(chain_name, chain_path)
        if chain_spec is None or chain_spec.loader is None:
            raise RuntimeError("could not load the If-chain selector validator")
        chain = sys.modules.get(chain_name)
        if chain is None:
            chain = importlib.util.module_from_spec(chain_spec)
            sys.modules[chain_name] = chain
            try:
                chain_spec.loader.exec_module(chain)
            except BaseException:
                sys.modules.pop(chain_name, None)
                raise
        try:
            chain.validate_profile_tuple(
                selector=elsif_chain_schema,
                profile="source-span",
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                block_parameter_schema=block_parameter_schema,
                block_ast_schema=block_ast_schema,
                unary_not_schema=unary_not_schema,
                other_selectors={
                    "projection_profile": projection_profile,
                    "source_root_require_prefix_schema": source_root_require_prefix_schema,
                    "nominal_if_else_schema": nominal_if_else_schema,
                    "nominal_unless_else_schema": nominal_unless_else_schema,
                    "is_a_predicate_schema": is_a_predicate_schema,
                    "ternary_expression_schema": ternary_expression_schema,
                    "empty_typed_hash_schema": empty_typed_hash_schema,
                    "empty_typed_array_schema": empty_typed_array_schema,
                    "index_read_schema": index_read_schema,
                    "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                    "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                    "union_type_schema": union_type_schema,
                    "method_ivar_assignment_schema": method_ivar_assignment_schema,
                    "raw_char_literal_schema": raw_char_literal_schema,
                    "method_keyword_separator_schema": method_keyword_separator_schema,
                    "case_schema": case_schema,
                },
            )
        except chain.IfChainProjectionError as error:
            raise RuntimeError(str(error)) from error
    if raw_char_literal_schema is not None:
        raw_char_path = Path(__file__).resolve().with_name("source_span_raw_char_literal_projection.py")
        raw_char_spec = importlib.util.spec_from_file_location("source_span_raw_char_literal_cli", raw_char_path)
        if raw_char_spec is None or raw_char_spec.loader is None:
            raise RuntimeError("could not load the raw CharLiteral selector validator")
        raw_char = importlib.util.module_from_spec(raw_char_spec)
        sys.modules[raw_char_spec.name] = raw_char
        raw_char_spec.loader.exec_module(raw_char)
        try:
            raw_char.validate_profile_tuple(
                profile="source-span",
                raw_char_literal_schema=raw_char_literal_schema,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                projection_profile=projection_profile,
                other_selectors={
                    "block_parameter_schema": block_parameter_schema,
                    "block_ast_schema": block_ast_schema,
                    "source_root_require_prefix_schema": source_root_require_prefix_schema,
                    "nominal_if_else_schema": nominal_if_else_schema,
                    "nominal_unless_else_schema": nominal_unless_else_schema,
                    "unary_not_schema": unary_not_schema,
                    "is_a_predicate_schema": is_a_predicate_schema,
                    "ternary_expression_schema": ternary_expression_schema,
                    "empty_typed_hash_schema": empty_typed_hash_schema,
                    "empty_typed_array_schema": empty_typed_array_schema,
                    "index_read_schema": index_read_schema,
                    "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                    "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                    "union_type_schema": union_type_schema,
                    "method_ivar_assignment_schema": method_ivar_assignment_schema,
                    "method_keyword_separator_schema": method_keyword_separator_schema,
                    "case_schema": case_schema,
                },
            )
        except raw_char.RawCharLiteralProjectionError as error:
            raise RuntimeError(str(error)) from error
    if method_keyword_separator_schema is not None:
        marker_path = Path(__file__).resolve().with_name("source_span_method_keyword_separator_projection.py")
        marker_spec = importlib.util.spec_from_file_location("source_span_method_keyword_separator_cli", marker_path)
        if marker_spec is None or marker_spec.loader is None:
            raise RuntimeError("could not load the method keyword separator selector validator")
        marker = importlib.util.module_from_spec(marker_spec)
        sys.modules[marker_spec.name] = marker
        marker_spec.loader.exec_module(marker)
        try:
            marker.validate_profile_tuple(
                profile="source-span",
                method_keyword_separator_schema=method_keyword_separator_schema,
                def_field_schema=def_field_schema,
                ast_field_schema=ast_field_schema,
                projection_profile=projection_profile,
                method_ivar_assignment_schema=method_ivar_assignment_schema,
                other_selectors={
                    "block_parameter_schema": block_parameter_schema,
                    "block_ast_schema": block_ast_schema,
                    "source_root_require_prefix_schema": source_root_require_prefix_schema,
                    "nominal_if_else_schema": nominal_if_else_schema,
                    "nominal_unless_else_schema": nominal_unless_else_schema,
                    "unary_not_schema": unary_not_schema,
                    "is_a_predicate_schema": is_a_predicate_schema,
                    "ternary_expression_schema": ternary_expression_schema,
                    "empty_typed_hash_schema": empty_typed_hash_schema,
                    "empty_typed_array_schema": empty_typed_array_schema,
                    "index_read_schema": index_read_schema,
                    "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                    "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                    "union_type_schema": union_type_schema,
                    "raw_char_literal_schema": raw_char_literal_schema,
                    "case_schema": case_schema,
                },
            )
        except marker.MethodKeywordSeparatorProjectionError as error:
            raise RuntimeError(str(error)) from error
    if (
        ternary_expression_schema is not None
        and projection_profile != "ternary-expression-full-ast-v1"
    ):
        raise RuntimeError(
            "ternary-expression-v1 requires the explicit ternary-expression full-AST profile"
        )
    raw_fields = {"schema", "profile", "source_sha256", "source", "pin"}
    if projection_profile is None:
        if set(fixture) != raw_fields:
            raise RuntimeError("raw source-span fixture contains unexpected top-level fields")
        if any(value is not None for value in (
            is_a_predicate_schema,
            ternary_expression_schema,
            empty_typed_hash_schema, visibility_multiline_signature_schema,
            method_ivar_generic_parameter_schema, union_type_schema, method_ivar_assignment_schema,
            empty_typed_array_schema, nominal_unless_else_schema,
        )):
            raise RuntimeError("empty typed literal selectors require the explicit comparison-only profile")
    else:
        if projection_profile == "empty-typed-hash-full-ast-v1":
            helper_path = Path(__file__).resolve().with_name("empty_typed_hash_projection.py")
            helper_spec = importlib.util.spec_from_file_location("empty_typed_hash_projection_cli", helper_path)
            if helper_spec is None or helper_spec.loader is None:
                raise RuntimeError("could not load the empty typed-hash selector validator")
            hash_projection = importlib.util.module_from_spec(helper_spec)
            sys.modules[helper_spec.name] = hash_projection
            helper_spec.loader.exec_module(hash_projection)
            try:
                fixture, _ = hash_projection.load_derived_fixture(
                    fixture_path, expected_profile=projection_profile
                )
                hash_projection.validate_profile_tuple(
                    profile=projection_profile,
                    empty_typed_hash_schema=empty_typed_hash_schema,
                    def_field_schema=def_field_schema,
                    ast_field_schema=ast_field_schema,
                    selectors={
                        "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                        "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                        "union_type_schema": union_type_schema,
                        "method_ivar_assignment_schema": method_ivar_assignment_schema,
                    },
                )
            except ValueError as error:
                raise RuntimeError(str(error)) from error
            if (
                block_parameter_schema is not None or block_ast_schema is not None
                or source_root_require_prefix_schema is not None or nominal_if_else_schema is not None
                or nominal_unless_else_schema is not None or unary_not_schema is not None
                or empty_typed_array_schema is not None or index_read_schema is not None
                or is_a_predicate_schema is not None
            ):
                raise RuntimeError("empty-hash profile cannot compose with unrelated source-span selectors")
        elif projection_profile in {
            "empty-typed-array-full-ast-v1", "empty-typed-array-consumer-full-ast-v1",
        }:
            helper_path = Path(__file__).resolve().with_name("empty_typed_array_projection.py")
            helper_spec = importlib.util.spec_from_file_location("empty_typed_array_projection_cli", helper_path)
            if helper_spec is None or helper_spec.loader is None:
                raise RuntimeError("could not load the empty typed-Array selector validator")
            array_projection = importlib.util.module_from_spec(helper_spec)
            sys.modules[helper_spec.name] = array_projection
            try:
                helper_spec.loader.exec_module(array_projection)
                fixture, _ = array_projection.load_derived_fixture(fixture_path)
                if fixture.get("projection_profile") != projection_profile:
                    raise RuntimeError("derived empty typed-Array fixture profile does not match the explicit selector")
                array_projection.validate_profile_tuple(
                    profile=projection_profile,
                    empty_typed_array_schema=empty_typed_array_schema,
                    empty_typed_hash_schema=empty_typed_hash_schema,
                    def_field_schema=def_field_schema,
                    ast_field_schema=ast_field_schema,
                    selectors={
                        "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                        "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                        "union_type_schema": union_type_schema,
                        "method_ivar_assignment_schema": method_ivar_assignment_schema,
                        "index_read_schema": index_read_schema,
                        "nominal_if_else_schema": nominal_if_else_schema,
                        "nominal_unless_else_schema": nominal_unless_else_schema,
                    },
                )
            except ValueError as error:
                raise RuntimeError(str(error)) from error
            if (
                block_parameter_schema is not None or block_ast_schema is not None
                or source_root_require_prefix_schema is not None or unary_not_schema is not None
                or is_a_predicate_schema is not None
            ):
                raise RuntimeError("empty typed-Array profile cannot compose with unrelated source-span selectors")
        elif projection_profile == "is-a-predicate-full-ast-v1":
            helper_path = Path(__file__).resolve().with_name("is_a_predicate_projection.py")
            helper_spec = importlib.util.spec_from_file_location("is_a_predicate_projection_cli", helper_path)
            if helper_spec is None or helper_spec.loader is None:
                raise RuntimeError("could not load the IsA predicate selector validator")
            is_a_projection = importlib.util.module_from_spec(helper_spec)
            sys.modules[helper_spec.name] = is_a_projection
            try:
                helper_spec.loader.exec_module(is_a_projection)
                is_a_projection.load_raw_fixture(
                    fixture_path, expected_profile=projection_profile
                )
                is_a_projection.validate_profile_tuple(
                    profile=projection_profile,
                    is_a_predicate_schema=is_a_predicate_schema,
                    def_field_schema=def_field_schema,
                    ast_field_schema=ast_field_schema,
                    union_type_schema=union_type_schema,
                    unary_not_schema=unary_not_schema,
                    selectors={
                        "is_a_predicate_schema": is_a_predicate_schema,
                        "def_field_schema": def_field_schema,
                        "ast_field_schema": ast_field_schema,
                        "union_type_schema": union_type_schema,
                        "unary_not_schema": unary_not_schema,
                        "empty_typed_hash_schema": empty_typed_hash_schema,
                        "empty_typed_array_schema": empty_typed_array_schema,
                        "index_read_schema": index_read_schema,
                        "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                        "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                        "method_ivar_assignment_schema": method_ivar_assignment_schema,
                        "block_parameter_schema": block_parameter_schema,
                        "block_ast_schema": block_ast_schema,
                        "source_root_require_prefix_schema": source_root_require_prefix_schema,
                        "nominal_if_else_schema": nominal_if_else_schema,
                        "nominal_unless_else_schema": nominal_unless_else_schema,
                    },
                )
            except ValueError as error:
                raise RuntimeError(str(error)) from error
        elif projection_profile == "ternary-expression-full-ast-v1":
            helper_path = Path(__file__).resolve().with_name("ternary_expression_projection.py")
            helper_spec = importlib.util.spec_from_file_location("ternary_expression_projection_cli", helper_path)
            if helper_spec is None or helper_spec.loader is None:
                raise RuntimeError("could not load the ternary expression selector validator")
            ternary_projection = importlib.util.module_from_spec(helper_spec)
            sys.modules[helper_spec.name] = ternary_projection
            try:
                helper_spec.loader.exec_module(ternary_projection)
                ternary_projection.load_raw_fixture(
                    fixture_path, expected_profile=projection_profile
                )
                ternary_projection.validate_profile_tuple(
                    profile=projection_profile,
                    ternary_expression_schema=ternary_expression_schema,
                    is_a_predicate_schema=is_a_predicate_schema,
                    def_field_schema=def_field_schema,
                    ast_field_schema=ast_field_schema,
                    union_type_schema=union_type_schema,
                    unary_not_schema=unary_not_schema,
                    selectors={
                        "ternary_expression_schema": ternary_expression_schema,
                        "is_a_predicate_schema": is_a_predicate_schema,
                        "def_field_schema": def_field_schema,
                        "ast_field_schema": ast_field_schema,
                        "union_type_schema": union_type_schema,
                        "unary_not_schema": unary_not_schema,
                        "empty_typed_hash_schema": empty_typed_hash_schema,
                        "empty_typed_array_schema": empty_typed_array_schema,
                        "index_read_schema": index_read_schema,
                        "visibility_multiline_signature_schema": visibility_multiline_signature_schema,
                        "method_ivar_generic_parameter_schema": method_ivar_generic_parameter_schema,
                        "method_ivar_assignment_schema": method_ivar_assignment_schema,
                        "block_parameter_schema": block_parameter_schema,
                        "block_ast_schema": block_ast_schema,
                        "source_root_require_prefix_schema": source_root_require_prefix_schema,
                        "nominal_if_else_schema": nominal_if_else_schema,
                        "nominal_unless_else_schema": nominal_unless_else_schema,
                    },
                )
            except ValueError as error:
                raise RuntimeError(str(error)) from error
        else:
            raise RuntimeError(f"unknown source-span comparison profile: {projection_profile}")
    if candidate_wire_output is not None:
        if candidate_wire_output.exists() or candidate_wire_output.is_symlink():
            raise RuntimeError(f"candidate wire output already exists: {candidate_wire_output}")
        candidate_wire_output = candidate_wire_output.resolve()
        if candidate_wire_output.exists() or candidate_wire_output.is_symlink():
            raise RuntimeError(f"candidate wire output already exists: {candidate_wire_output}")
        if not candidate_wire_output.parent.is_dir():
            raise RuntimeError("candidate wire output parent directory must already exist")
    if not isinstance(fixture.get("source"), str) or len(fixture["source"].encode("utf-8")) > MAX_SOURCE_SPAN_BYTES:
        raise RuntimeError(f"source-span source must be UTF-8 text of at most {MAX_SOURCE_SPAN_BYTES} bytes")
    if (ast_field_schema == "call-block-params-v1" or block_parameter_schema is not None) and (
        def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema not in {"generic-types-v2", "call-block-params-v1"}
        or block_parameter_schema not in {None, "call-block-params-v1"}
    ):
        raise RuntimeError(
            "call-block-params-v1 requires call-block-full-ast-v1 Def and generic-types-v2 AST schemas"
        )
    if source_root_require_prefix_schema is not None and (
        source_root_require_prefix_schema != "source-root-require-prefix-v1"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or block_parameter_schema is not None
    ):
        raise RuntimeError(
            "source-root-require-prefix-v1 requires call-block-full-ast-v1 Def, generic-types-v2 AST, "
            "and no unrelated source-span selector"
        )
    if nominal_if_else_schema is not None and (
        nominal_if_else_schema != "nominal-if-else-v1"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or block_parameter_schema is not None
        or source_root_require_prefix_schema not in {None, "source-root-require-prefix-v1"}
    ):
        raise RuntimeError(
            "nominal-if-else-v1 requires call-block-full-ast-v1 Def, generic-types-v2 AST, "
            "and no unrelated source-span selector"
        )
    if unary_not_schema is not None and (
        unary_not_schema != "unary-not-v1"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or block_parameter_schema not in {None, "call-block-params-v1"}
        or source_root_require_prefix_schema not in {None, "source-root-require-prefix-v1"}
        or nominal_if_else_schema not in {None, "nominal-if-else-v1"}
        or (block_parameter_schema is not None and (
            source_root_require_prefix_schema is not None or nominal_if_else_schema is not None
        ))
    ):
        raise RuntimeError(
            "unary-not-v1 requires call-block-full-ast-v1 Def and generic-types-v2 AST schemas; "
            "only independently validated block-parameter, root-Require, or nominal-if selectors may compose"
        )
    if block_ast_schema is not None and (
        block_ast_schema != "source-span-full-ast-block-v1"
        or def_field_schema != "call-block-full-ast-v1"
        or ast_field_schema != "generic-types-v2"
        or block_parameter_schema != "call-block-params-v1"
        or source_root_require_prefix_schema is not None
        or nominal_if_else_schema is not None
        or unary_not_schema not in {None, "unary-not-v1"}
    ):
        raise RuntimeError(
            "source-span-full-ast-block-v1 requires call-block-full-ast-v1 Def, generic-types-v2 AST, "
            "call-block-params-v1, and may compose only with unary-not-v1"
        )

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
    pin_document = fixture.get("pin")
    pin_ast = pin_document.get("ast") if isinstance(pin_document, dict) else None
    normalizer.SourceSpanProjector.validate_pin_char_literal_schema(pin_ast, raw_char_literal_schema)
    if method_keyword_separator_schema is not None:
        marker.validate_pin_ast(pin_ast, fixture["source"].encode("utf-8"), method_keyword_separator_schema)

    toolchain_manifest = json.loads((repository / "tools/native/toolchain-manifest.json").read_text())
    with tempfile.TemporaryDirectory(prefix="adamas-source-span-") as temporary:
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
        if generic_value_schema is not None:
            command.extend((ast_field_schema, "", generic_value_schema))
        elif ast_field_schema == "call-block-params-v1" or block_parameter_schema is not None:
            command.append("call-block-params-v1")
        pin_child_timeout = 90 if (
            raw_char_literal_schema is not None
            or method_keyword_separator_schema is not None
            or case_schema is not None
        ) else 120
        result = runner.run_bounded(command, cwd=repository, env=candidate_env, timeout=pin_child_timeout, label="source-span-candidate-wire")
        if result.returncode:
            raise RuntimeError(
                f"source-span candidate serializer failed ({result.returncode})\n"
                f"stdout:\n{result.stdout}\nstderr:\n{result.stderr}"
            )
        comparison = normalizer.compare_files(
            wire_path,
            fixture_path,
            def_field_schema=def_field_schema,
            ast_field_schema=ast_field_schema,
            block_parameter_schema=block_parameter_schema,
            block_ast_schema=block_ast_schema,
            source_root_require_prefix_schema=source_root_require_prefix_schema,
            nominal_if_else_schema=nominal_if_else_schema,
            elsif_chain_schema=elsif_chain_schema,
            assignment_rhs_if_schema=assignment_rhs_if_schema,
            nominal_unless_else_schema=nominal_unless_else_schema,
            unary_not_schema=unary_not_schema,
            profile=projection_profile,
            is_a_predicate_schema=is_a_predicate_schema,
            ternary_expression_schema=ternary_expression_schema,
            empty_typed_hash_schema=empty_typed_hash_schema,
            empty_typed_array_schema=empty_typed_array_schema,
            raw_char_literal_schema=raw_char_literal_schema,
            method_keyword_separator_schema=method_keyword_separator_schema,
            case_schema=case_schema,
            index_read_schema=index_read_schema,
            visibility_multiline_signature_schema=visibility_multiline_signature_schema,
            method_ivar_generic_parameter_schema=method_ivar_generic_parameter_schema,
            union_type_schema=union_type_schema,
            method_ivar_assignment_schema=method_ivar_assignment_schema,
            generic_value_schema=generic_value_schema,
        )
        retained_wire_sha256 = None
        if candidate_wire_output is not None:
            wire_bytes = wire_path.read_bytes()
            try:
                with candidate_wire_output.open("xb") as output:
                    output.write(wire_bytes)
            except FileExistsError as error:
                raise RuntimeError(f"candidate wire output appeared during comparison: {candidate_wire_output}") from error
            retained_wire_sha256 = hashlib.sha256(wire_bytes).hexdigest()

    print(
        "parser source-span comparison passed: "
        f"{comparison['projected_node_count']} pin nodes; "
        f"{comparison['candidate_refs_seen']} candidate refs; "
        f"{len(comparison['derived'])} shorthand-derived assignments"
    )
    if candidate_wire_output is not None:
        print(f"retained candidate wire: {candidate_wire_output} sha256={retained_wire_sha256}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--crystal", type=Path, required=True)
    parser.add_argument("--profile", choices=("core", "functions", "source-unit", "nominal-declarations", "source-span"))
    parser.add_argument(
        "--source-span-def-schema",
        choices=("legacy-v1", "shared-types-v1", "call-block-full-ast-v1"),
        default="legacy-v1",
        help="explicit Crystal::Def field contract for source-span pin fixtures",
    )
    parser.add_argument(
        "--source-span-ast-schema",
        choices=(
            "legacy-v1", "shared-types-v1", "call-block-full-ast-v1",
            "generic-types-v1", "generic-types-v2", "call-block-params-v1",
        ),
        default="legacy-v1",
        help="explicit non-Def AST field contract for source-span pin fixtures",
    )
    parser.add_argument(
        "--source-span-block-parameter-schema",
        choices=("call-block-params-v1",),
        help="explicit isolated receiver CallWithBlock parameter projection capability",
    )
    parser.add_argument(
        "--source-span-block-ast-schema",
        choices=("source-span-full-ast-block-v1",),
        help="explicit full Crystal::Block AST field vocabulary, independent of parameter admission",
    )
    parser.add_argument(
        "--source-span-root-require-prefix-schema",
        choices=("source-root-require-prefix-v1",),
        help="explicit direct top-level Require-prefix source-span capability",
    )
    parser.add_argument(
        "--source-span-nominal-if-else-schema",
        choices=("nominal-if-else-v1",),
        help="explicit nominal method block-If else source-span capability",
    )
    parser.add_argument(
        "--source-span-elsif-chain-schema",
        choices=("if-elsif-chain-v1",),
        help="explicit source-authenticated linked-If elsif-chain projection capability",
    )
    parser.add_argument(
        "--source-span-assignment-rhs-if-schema",
        choices=("assignment-rhs-if-v1",),
        help="explicit source-authenticated nominal assignment-RHS If projection capability",
    )
    parser.add_argument(
        "--source-span-nominal-unless-else-schema",
        choices=("nominal-unless-else-v1",),
        help="explicit nominal method block-Unless else source-span capability",
    )
    parser.add_argument(
        "--source-span-unary-not-schema",
        choices=("unary-not-v1",),
        help="explicit source-owned prefix-Not source-span capability",
    )
    parser.add_argument(
        "--source-span-projection-profile",
        choices=(
            "is-a-predicate-full-ast-v1",
            "ternary-expression-full-ast-v1",
            "empty-typed-hash-full-ast-v1",
            "empty-typed-array-full-ast-v1",
            "empty-typed-array-consumer-full-ast-v1",
        ),
        help="explicit comparison-only source-span projection profile",
    )
    parser.add_argument(
        "--source-span-is-a-predicate-schema",
        choices=("is-a-predicate-v1",),
        help="explicit source-authenticated IsAPredicate projection capability",
    )
    parser.add_argument(
        "--source-span-ternary-expression-schema",
        choices=("ternary-expression-v1",),
        help="explicit source-authenticated Ternary and composed IsA full-AST capability",
    )
    parser.add_argument(
        "--source-span-empty-typed-hash-schema",
        choices=("empty-typed-hash-v1",),
        help="explicit source-authenticated empty typed-hash projection capability",
    )
    parser.add_argument(
        "--source-span-empty-typed-array-schema",
        choices=("empty-typed-array-v1",),
        help="explicit source-authenticated empty typed-array projection capability",
    )
    parser.add_argument(
        "--source-span-index-read-schema",
        choices=("index-read-v1",),
        help="consumer-profile index-read preservation selector",
    )
    parser.add_argument(
        "--source-span-visibility-multiline-signature-schema",
        choices=("visibility-multiline-signature-v1",),
        help="inventory-owner selector required by the empty typed-hash profile",
    )
    parser.add_argument(
        "--source-span-method-ivar-generic-parameter-schema",
        choices=("method-ivar-generic-parameter-v1",),
        help="inventory-owner selector required by the empty typed-hash profile",
    )
    parser.add_argument(
        "--source-span-union-type-schema",
        choices=("union-type-v1",),
        help="inventory-owner selector required by the empty typed-hash profile",
    )
    parser.add_argument(
        "--source-span-method-ivar-assignment-schema",
        choices=("method-ivar-assignment-v1",),
        help="inventory-owner selector required by the empty typed-hash profile",
    )
    parser.add_argument(
        "--source-span-char-literal-schema",
        choices=("raw-char-literal-v1",),
        help="explicit single-scalar raw CharLiteral projection in the selected full-AST tuple",
    )
    parser.add_argument(
        "--source-span-method-keyword-separator-schema",
        choices=("method-keyword-separator-v1",),
        help="explicit source-authenticated bare method keyword-only separator projection",
    )
    parser.add_argument(
        "--source-span-case-schema",
        choices=("case-when-full-ast-v1",),
        help="explicit source-span Crystal::Case projection in the existing full-AST tuple",
    )
    parser.add_argument(
        "--source-span-generic-value-schema",
        choices=("generic-value-v1",),
        help="explicit method-owned GenericApplication value projection capability",
    )
    parser.add_argument(
        "--source-span-candidate-wire-output",
        type=Path,
        help="optionally retain the passing candidate wire at a new path (never overwrites)",
    )
    parser.add_argument(
        "--nominal-type-schema",
        choices=("legacy-v1", "generic-types-v1", "generic-types-v2"),
        default="legacy-v1",
        help="explicit nominal declaration grammar/adapter contract",
    )
    parser.add_argument(
        "--nominal-v2-owner-mixed-member-control",
        action="store_true",
        help="run the one fixed getter-followed-by-ordinary-method v2 mixed-member parity control",
    )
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
        [sys.executable, "-I", "-B", "-S", str(repository / "scripts/prepare_oracle.py"), "--verify", "--manifest", str(manifest_path)],
        cwd=repository,
        env=os.environ,
    )

    env = os.environ.copy()
    env["CRYSTAL_PATH"] = f"{source_root / 'lib'}:{source_root / 'src'}"
    env.setdefault(
        "CRYSTAL_CACHE_DIR",
        str(Path(tempfile.gettempdir()) / "adamas-parser-slice-compare-cache"),
    )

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
    if profile != "nominal-declarations" and args.nominal_type_schema != "legacy-v1":
        raise RuntimeError("nominal type schema selector is only valid for the nominal-declarations profile")
    if args.nominal_v2_owner_mixed_member_control and profile != "nominal-declarations":
        raise RuntimeError("the owner mixed-member control is only valid for nominal-declarations")
    if profile == "source-span":
        return compare_source_span_fixture(
            fixture_path=fixture_path,
            candidate_path=candidate_path,
            crystal=crystal,
            repository=repository,
            env=env,
            def_field_schema=args.source_span_def_schema,
            ast_field_schema=args.source_span_ast_schema,
            block_parameter_schema=args.source_span_block_parameter_schema,
            block_ast_schema=args.source_span_block_ast_schema,
            source_root_require_prefix_schema=args.source_span_root_require_prefix_schema,
            nominal_if_else_schema=args.source_span_nominal_if_else_schema,
            elsif_chain_schema=args.source_span_elsif_chain_schema,
            assignment_rhs_if_schema=args.source_span_assignment_rhs_if_schema,
            nominal_unless_else_schema=args.source_span_nominal_unless_else_schema,
            unary_not_schema=args.source_span_unary_not_schema,
            projection_profile=args.source_span_projection_profile,
            is_a_predicate_schema=args.source_span_is_a_predicate_schema,
            ternary_expression_schema=args.source_span_ternary_expression_schema,
            empty_typed_hash_schema=args.source_span_empty_typed_hash_schema,
            empty_typed_array_schema=args.source_span_empty_typed_array_schema,
            index_read_schema=args.source_span_index_read_schema,
            visibility_multiline_signature_schema=args.source_span_visibility_multiline_signature_schema,
            method_ivar_generic_parameter_schema=args.source_span_method_ivar_generic_parameter_schema,
            union_type_schema=args.source_span_union_type_schema,
            method_ivar_assignment_schema=args.source_span_method_ivar_assignment_schema,
            raw_char_literal_schema=args.source_span_char_literal_schema,
            method_keyword_separator_schema=args.source_span_method_keyword_separator_schema,
            case_schema=args.source_span_case_schema,
            generic_value_schema=args.source_span_generic_value_schema,
            candidate_wire_output=args.source_span_candidate_wire_output,
        )
    if (
        args.source_span_def_schema != "legacy-v1"
        or args.source_span_ast_schema != "legacy-v1"
        or args.source_span_block_parameter_schema is not None
        or args.source_span_block_ast_schema is not None
        or args.source_span_root_require_prefix_schema is not None
        or args.source_span_nominal_if_else_schema is not None
        or args.source_span_elsif_chain_schema is not None
        or args.source_span_assignment_rhs_if_schema is not None
        or args.source_span_nominal_unless_else_schema is not None
        or args.source_span_unary_not_schema is not None
        or args.source_span_projection_profile is not None
        or args.source_span_is_a_predicate_schema is not None
        or args.source_span_ternary_expression_schema is not None
        or args.source_span_empty_typed_hash_schema is not None
        or args.source_span_empty_typed_array_schema is not None
        or args.source_span_index_read_schema is not None
        or args.source_span_visibility_multiline_signature_schema is not None
        or args.source_span_method_ivar_generic_parameter_schema is not None
        or args.source_span_union_type_schema is not None
        or args.source_span_method_ivar_assignment_schema is not None
        or args.source_span_char_literal_schema is not None
        or args.source_span_method_keyword_separator_schema is not None
        or args.source_span_case_schema is not None
        or args.source_span_generic_value_schema is not None
        or args.source_span_candidate_wire_output is not None
    ):
        raise RuntimeError("source-span schema selectors are only valid for the source-span profile")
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
        if args.nominal_v2_owner_mixed_member_control:
            if args.nominal_type_schema != "generic-types-v2":
                raise RuntimeError("the owner mixed-member control requires --nominal-type-schema generic-types-v2")
            if (len(fixture_rows) != 1 or fixture_rows[0] != {
                    "name": V2_OWNER_MIXED_MEMBER_CONTROL_NAME,
                    "source": V2_OWNER_MIXED_MEMBER_CONTROL_SOURCE,
                    "expectation": "oracle",
                }):
                raise RuntimeError("owner mixed-member control fixture must contain its one exact fixed source row")
        else:
            selected_expectations = {
                "generic-types-v1": GENERIC_NOMINAL_EXPECTATIONS,
                "generic-types-v2": GENERIC_NOMINAL_V2_EXPECTATIONS,
            }.get(args.nominal_type_schema, NOMINAL_EXPECTATIONS)
            actual_by_expectation = {
                expectation: {row["name"] for row in fixture_rows if row.get("expectation") == expectation}
                for expectation in selected_expectations
            }
            if actual_by_expectation != selected_expectations:
                if args.nominal_type_schema == "generic-types-v1":
                    raise RuntimeError("generic nominal parser fixture IDs and labeled partition must match its exact 27-row corpus: 12 oracle, 10 unsupported, 5 rejected")
                if args.nominal_type_schema == "generic-types-v2":
                    raise RuntimeError("generic-types-v2 nominal parser fixture IDs and labeled partition must match its exact 39-row corpus: 22 oracle, 12 unsupported, 5 rejected")
                raise RuntimeError("nominal parser fixture IDs and labeled partition must match the admitted 43-row corpus: 26 oracle, 9 unsupported, 8 rejected")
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

    candidate_command = [str(crystal), "run", str(candidate_path), "--", str(fixture_path), profile]
    if args.nominal_type_schema in {"generic-types-v1", "generic-types-v2"}:
        candidate_command.append(args.nominal_type_schema)
    candidate_output = run(
        candidate_command,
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
        oracle_command = [str(crystal), "run", str(adapter), "--", str(fixture_path), profile]
        if args.nominal_type_schema in {"generic-types-v1", "generic-types-v2"}:
            oracle_command.append(args.nominal_type_schema)
        oracle_output = run(
            oracle_command,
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
