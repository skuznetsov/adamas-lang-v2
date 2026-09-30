require "json"
require "../../src/adamas_v2"

private def parser_revision(fixture : JSON::Any) : AdamasV2::SourceRevision
  unit = AdamasV2::SourceUnitKey.new("parser-candidate", "mem://parser-slice", "root")
  AdamasV2::SourceRevision.capture(unit, fixture["source"].as_s.to_slice)
end

private def emit_range(json : JSON::Builder, start_byte : Int64, end_byte : Int64) : Nil
  json.array do
    json.number(start_byte)
    json.number(end_byte)
  end
end

private def emit_node(json : JSON::Builder, tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef) : Nil
  node = tree.resolve(ref)
  json.object do
    case node.kind
    when .nop?
      json.field "kind", "Nop"
    when .expressions?
      json.field "kind", "Expressions"
      json.field "paren", false
      json.field "children" do
        json.array { node.children.each { |child| emit_node(json, tree, child) } }
      end
    when .expressions_paren?
      json.field "kind", "Expressions"
      json.field "paren", true
      json.field "children" do
        json.array { node.children.each { |child| emit_node(json, tree, child) } }
      end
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
      json.field "receiver" do
        if children.size == 1
          emit_node(json, tree, children.first)
        elsif children.size == 2
          emit_node(json, tree, children.first)
        else
          json.null
        end
      end
      json.field "args" do
        json.array do
          if children.size == 2
            emit_node(json, tree, children[1])
          end
        end
      end
    when .assign?
      children = node.children
      json.field "kind", "Assign"
      json.field "target" do
        emit_node(json, tree, children[0])
      end
      json.field "value" do
        emit_node(json, tree, children[1])
      end
    when .if?
      children = node.children
      json.field "kind", "If"
      json.field "condition" do
        emit_node(json, tree, children[0])
      end
      json.field "then" do
        emit_node(json, tree, children[1])
      end
      json.field "else" do
        emit_node(json, tree, children[2])
      end
    when .while?
      children = node.children
      json.field "kind", "While"
      json.field "condition" do
        emit_node(json, tree, children[0])
      end
      json.field "body" do
        emit_node(json, tree, children[1])
      end
    end
  end
end

fixture_path = ARGV[0]? || "spec/frontend/fixtures/parser_slice.json"
fixtures = JSON.parse(File.read(fixture_path))

output = JSON.build do |json|
  json.object do
    json.field "schema", 1
    json.field "candidate", "AdamasV2"
    json.field "cases" do
      json.array do
        fixtures["cases"].as_a.each do |fixture|
          revision = parser_revision(fixture)
          result = AdamasV2::Parser.new(revision).parse
          json.object do
            json.field "name", fixture["name"].as_s
            json.field "status", result.status.to_s
            json.field "ast" do
              if tree = result.tree
                emit_node(json, tree, tree.root)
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
