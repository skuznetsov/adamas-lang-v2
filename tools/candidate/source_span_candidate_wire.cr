require "json"
require "digest/sha256"
require "../../src/adamas_v2"

private def emit_span(json : JSON::Builder, span : AdamasV2::SourceSpan) : Nil
  json.array do
    json.number(span.start_byte)
    json.number(span.end_byte)
  end
end

private def emit_node(
  json : JSON::Builder,
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  ast_field_schema : String,
) : Nil
  node = tree.resolve(ref)
  parameters = node.block_parameters
  header = node.header_span
  if node.kind.block?
    if ast_field_schema != "call-block-params-v1" && (!parameters.empty? || header)
      raise "legacy candidate AST schema cannot discard Block parameter metadata"
    end
    if ast_field_schema == "call-block-params-v1" && parameters.empty? && header
      raise "call-block-params-v1 cannot encode an empty Block header"
    end
  elsif !parameters.empty? || header
    raise "non-Block syntax node carries Block parameter metadata"
  end
  json.object do
    json.field "ref", ref.index
    json.field "kind", node.kind.to_s
    json.field "span" { emit_span(json, node.span) }

    if name = node.name
      json.field "name", name
    end
    if value = node.value
      json.field "value", value
    end
    if call_form = node.call_form
      json.field "call_form", call_form.to_s
    end
    if name_span = node.name_span
      json.field "name_span" { emit_span(json, name_span) }
    end
    json.field "path_is_absolute", node.path_is_absolute
    json.field "is_struct", node.is_struct
    json.field "is_abstract", node.is_abstract
    if visibility = node.visibility
      json.field "visibility", visibility.to_s
    end
    if end_span = node.end_span
      json.field "end_span" { emit_span(json, end_span) }
    end
    if literal = node.integer_literal
      json.field "integer_literal" do
        json.object do
          json.field "kind", literal.kind.to_s
          json.field "raw_spelling", literal.raw_spelling
          json.field "value", literal.value
        end
      end
    end

    if ast_field_schema == "call-block-params-v1" && node.kind.block?
      json.field "block_parameters" do
        json.array do
          parameters.each do |parameter|
            json.object do
              json.field "name", parameter.name
              json.field "name_span" { emit_span(json, parameter.name_span) }
            end
          end
        end
      end
      if header
        json.field "header_span" { emit_span(json, header) }
      else
        json.field "header_span", nil
      end
    end

    json.field "children" do
      json.array do
        node.children.each do |child|
          emit_node(json, tree, child, ast_field_schema)
        end
      end
    end
  end
end

fixture_path = ARGV[0]? || raise "expected frozen SourceSpan fixture path"
output_path = ARGV[1]? || raise "expected candidate wire output path"
ast_field_schema = ARGV[2]? || "generic-types-v2"
tuple_literal_schema = ARGV[3]?
generic_value_schema = ARGV[4]?
unless {"generic-types-v2", "call-block-params-v1"}.includes?(ast_field_schema)
  raise "unsupported candidate AST field schema: #{ast_field_schema}"
end
if generic_value_schema
  unless generic_value_schema == "generic-value-v1"
    raise "unsupported GenericApplication projection schema: #{generic_value_schema}"
  end
  unless ast_field_schema == "generic-types-v2"
    raise "generic-value-v1 requires the generic-types-v2 AST field schema"
  end
  unless tuple_literal_schema == ""
    raise "generic-value-v1 does not combine with a TupleLiteral projection selector"
  end
  tuple_literal_schema = nil
end
if tuple_literal_schema
  unless tuple_literal_schema == "tuple-full-ast-v1"
    raise "unsupported TupleLiteral projection schema: #{tuple_literal_schema}"
  end
  unless ast_field_schema == "generic-types-v2"
    raise "tuple-full-ast-v1 requires the generic-types-v2 AST field schema"
  end
end
fixture = JSON.parse(File.read(fixture_path))
source = fixture["source"].as_s
source_hash = Digest::SHA256.hexdigest(source)
unless source_hash == fixture["source_sha256"].as_s
  raise "fixture source digest does not match its declared identity"
end

revision = AdamasV2::SourceRevision.capture(
  AdamasV2::SourceUnitKey.new("source-span-projection", "mem://source-span/fixture", "root"),
  source.to_slice
)
result = AdamasV2::Parser.new(revision).parse
unless result.status.complete?
  issue = result.issue
  raise "candidate parse status #{result.status}: #{issue.try(&.message)}"
end
tree = result.tree || raise "Complete parser result omitted its tree"
unless tree.revision.id == result.revision.id
  raise "candidate tree revision differs from ParseResult revision"
end

File.write(output_path, JSON.build do |json|
  json.object do
    json.field "schema", 1
    json.field "candidate", "AdamasV2"
    if ast_field_schema == "call-block-params-v1"
      json.field "ast_field_schema", ast_field_schema
    end
    if tuple_literal_schema
      json.field "tuple_literal_schema", tuple_literal_schema
    end
    if generic_value_schema
      json.field "generic_value_schema", generic_value_schema
    end
    json.field "cases" do
      json.array do
        json.object do
          json.field "name", "source-span"
          json.field "status", result.status.to_s
          json.field "tree" do
            json.object do
              json.field "source_sha256", source_hash
              json.field "node_count", tree.nodes.size
              json.field "root" do
                emit_node(json, tree, tree.root, ast_field_schema)
              end
            end
          end
        end
      end
    end
  end
end)

puts "serialized Complete candidate tree: #{tree.nodes.size} syntax nodes"
