require "json"
require "../../src/adamas_v2"

private def fixture_source(fixture : JSON::Any, profile : String) : String
  if profile == "functions"
    fixture["source_parts"].as_a.map { |part| part["source"].as_s }.join
  else
    fixture["source"].as_s
  end
end

private def parser_revision(fixture : JSON::Any, profile : String) : AdamasV2::SourceRevision
  unit = AdamasV2::SourceUnitKey.new("parser-candidate", "mem://parser-slice", "root")
  AdamasV2::SourceRevision.capture(unit, fixture_source(fixture, profile).to_slice)
end

private def emit_range(json : JSON::Builder, start_byte : Int64, end_byte : Int64) : Nil
  json.array do
    json.number(start_byte)
    json.number(end_byte)
  end
end

private def emit_type_name(json : JSON::Builder, tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef) : Nil
  node = tree.resolve(ref)
  json.object do
    json.field "kind", "TypeName"
    json.field "value", node.value.not_nil!
  end
end

private def emit_node(json : JSON::Builder, tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef, profile : String = "core") : Nil
  function_profile = profile == "functions"
  source_unit_profile = profile == "source-unit"
  call_form_profile = function_profile || source_unit_profile
  node = tree.resolve(ref)
  json.object do
    case node.kind
    when .nop?
      json.field "kind", "Nop"
    when .expressions?
      json.field "kind", "Expressions"
      json.field "paren", false
      json.field "children" do
        json.array { node.children.each { |child| emit_node(json, tree, child, profile) } }
      end
    when .expressions_paren?
      json.field "kind", "Expressions"
      json.field "paren", true
      json.field "children" do
        json.array { node.children.each { |child| emit_node(json, tree, child, profile) } }
      end
    when .string_literal?
      raise "candidate StringLiteral is outside the source-unit profile" unless source_unit_profile
      json.field "kind", "StringLiteral"
      json.field "value", node.value.not_nil!
    when .require?
      raise "candidate Require is outside the source-unit profile" unless source_unit_profile
      json.field "kind", "Require"
      json.field "value", node.value.not_nil!
    when .number_literal?
      value = node.value.not_nil!
      json.field "kind", "NumberLiteral"
      json.field "value", value
      numeric_value = value.to_i64
      json.field "numeric_kind", numeric_value.in?(Int32::MIN.to_i64..Int32::MAX.to_i64) ? "i32" : "i64"
    when .bool_literal?
      json.field "kind", "BoolLiteral"
      json.field "value", node.value == "true"
    when .var?
      json.field "kind", "Var"
      json.field "name", node.name.not_nil!
    when .call?
      children = node.children
      json.field "kind", "Call"
      json.field "name", node.name.not_nil!
      if call_form_profile
        json.field "form", node.call_form.not_nil!.to_s
      end
      receiver = if call_form_profile
                   children.first if node.call_form.try(&.operator?) && !children.empty?
                 else
                   children.first if children.size.in?(1, 2)
                 end
      json.field "receiver" do
        if child = receiver
          emit_node(json, tree, child, profile)
        else
          json.null
        end
      end
      json.field "args" do
        json.array do
          if call_form_profile
            if node.call_form.try(&.operator?)
              emit_node(json, tree, children[1], profile) if children.size == 2
            else
              children.each { |child| emit_node(json, tree, child, profile) }
            end
          else
            emit_node(json, tree, children[1], profile) if children.size == 2
          end
        end
      end
    when .assign?
      children = node.children
      json.field "kind", "Assign"
      json.field "target" do
        emit_node(json, tree, children[0], profile)
      end
      json.field "value" do
        emit_node(json, tree, children[1], profile)
      end
    when .if?
      children = node.children
      json.field "kind", "If"
      json.field "condition" do
        emit_node(json, tree, children[0], profile)
      end
      json.field "then" do
        emit_node(json, tree, children[1], profile)
      end
      json.field "else" do
        emit_node(json, tree, children[2], profile)
      end
    when .while?
      children = node.children
      json.field "kind", "While"
      json.field "condition" do
        emit_node(json, tree, children[0], profile)
      end
      json.field "body" do
        emit_node(json, tree, children[1], profile)
      end
    when .function_def?
      raise "candidate FunctionDef is outside the functions profile" unless function_profile
      signature = tree.resolve(node.children[0])
      signature_children = signature.children
      result_type = signature_children.last
      json.field "kind", "FunctionDef"
      json.field "name", node.name.not_nil!
      json.field "args" do
        json.array do
          signature_children[0...-1].each do |parameter_ref|
            parameter = tree.resolve(parameter_ref)
            json.object do
              json.field "name", parameter.name.not_nil!
              json.field "restriction" do
                emit_type_name(json, tree, parameter.children.first)
              end
            end
          end
        end
      end
      json.field "body" do
        body = tree.resolve(node.children[1])
        if child = body.children.first?
          emit_node(json, tree, child, profile)
        else
          json.object { json.field "kind", "Nop" }
        end
      end
      json.field "return_type" do
        emit_type_name(json, tree, result_type)
      end
    else
      raise "candidate adapter encountered an unhandled syntax node kind: #{node.kind}"
    end
  end
end

fixture_path = ARGV[0]? || "spec/frontend/fixtures/parser_slice.json"
fixtures = JSON.parse(File.read(fixture_path))
fixture_profile = fixtures["profile"]?.try(&.as_s)
profile = ARGV[1]? || fixture_profile || "core"
unless profile.in?("core", "functions", "source-unit")
  raise ArgumentError.new("fixture profile does not match parser projection profile")
end
if profile_argument = ARGV[1]?
  unless profile_argument.in?("core", "functions", "source-unit")
    raise ArgumentError.new("fixture profile does not match parser projection profile")
  end
  raise ArgumentError.new("fixture profile does not match parser projection profile") if profile_argument != "core" && fixture_profile != profile_argument
  raise ArgumentError.new("fixture profile does not match parser projection profile") if profile_argument == "core" && fixture_profile
end
if fixture_profile && fixture_profile != profile
  raise ArgumentError.new("fixture profile does not match parser projection profile")
end

output = JSON.build do |json|
  json.object do
    json.field "schema", 1
    json.field "candidate", "AdamasV2"
    json.field "cases" do
      json.array do
        fixtures["cases"].as_a.each do |fixture|
          revision = parser_revision(fixture, profile)
          result = AdamasV2::Parser.new(revision).parse
          json.object do
            json.field "name", fixture["name"].as_s
            json.field "status", result.status.to_s
            json.field "ast" do
              if tree = result.tree
                emit_node(json, tree, tree.root, profile)
              else
                json.null
              end
            end
            if issue = result.issue
              json.field "issue", issue.code.to_s
              json.field "issue_range" do
                case range = issue.range
                when AdamasV2::SourceSpan
                  emit_range(json, range.start_byte, range.end_byte)
                when AdamasV2::RawByteRange
                  emit_range(json, range.start_byte, range.end_byte)
                end
              end
            else
              json.field "issue", nil
              json.field "issue_range", nil
            end
          end
        end
      end
    end
  end
end

puts output
