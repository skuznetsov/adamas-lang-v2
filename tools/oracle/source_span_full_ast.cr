require "json"
require "digest/sha256"
require "set"
require "compiler/crystal/syntax"

class SourceSpanPinNodeCounter
  property value : Int32 = 0
  getter receiver_shorthand_block_projection : Bool

  def initialize(@receiver_shorthand_block_projection : Bool)
  end
end

private def source_span_pin_byte_offset(source : String, location : Crystal::Location?) : Int32?
  return nil unless location
  source_span_pin_byte_offset(source, location.line_number, location.column_number)
end

private def source_span_pin_byte_offset(source : String, line_number : Int32, column_number : Int32) : Int32
  raise "invalid source location line" unless line_number >= 1
  raise "invalid source location column" unless column_number >= 1
  line_start = 0
  line = 1
  while line < line_number
    newline = nil.as(Int32?)
    index = line_start
    while index < source.bytesize
      if source.byte_at(index) == '\n'.ord.to_u8
        newline = index
        break
      end
      index += 1
    end
    line_end = newline || raise "location line exceeds source"
    line_start = line_end + 1
    line += 1
  end
  line_end = line_start
  while line_end < source.bytesize && source.byte_at(line_end) != '\n'.ord.to_u8
    line_end += 1
  end
  line_text = source.byte_slice(line_start, line_end - line_start)
  byte_in_line = line_text.char_index_to_byte_index(column_number - 1) || raise "location column exceeds source"
  line_start + byte_in_line
end

private def source_span_pin_emit_location(json : JSON::Builder, source : String, location : Crystal::Location?) : Nil
  unless location
    json.null
    return
  end
  json.object do
    json.field "filename", "<source>"
    json.field "line", location.line_number
    json.field "column", location.column_number
    json.field "byte_offset", source_span_pin_byte_offset(source, location)
  end
end

private def source_span_pin_emit_child(
  json : JSON::Builder,
  edge : String,
  child : Crystal::ASTNode,
  source : String,
  counter : SourceSpanPinNodeCounter,
  parent : Crystal::ASTNode? = nil,
) : Nil
  json.object do
    json.field "edge", edge
    json.field "node" { source_span_pin_emit_node(json, child, source, counter, parent) }
  end
end

private def source_span_pin_emit_node(
  json : JSON::Builder,
  node : Crystal::ASTNode,
  source : String,
  counter : SourceSpanPinNodeCounter,
  parent : Crystal::ASTNode? = nil,
) : Nil
  node_id = counter.value
  counter.value += 1
  json.object do
    json.field "id", node_id
    json.field "kind", node.class.name
    json.field "location" { source_span_pin_emit_location(json, source, node.location) }
    json.field "end_location" { source_span_pin_emit_location(json, source, node.end_location) }
    json.field "name_location" { source_span_pin_emit_location(json, source, node.name_location) }
    json.field "fields" do
      json.object do
        case node
        when Crystal::ClassDef
          raise "unsupported ClassDef metadata" unless node.doc.nil?
          json.field "type_vars" do
            if values = node.type_vars
              json.array { values.each { |value| json.string(value) } }
            else
              json.null
            end
          end
          json.field "splat_index", node.splat_index
          json.field "abstract", node.abstract?
          json.field "struct", node.struct?
          json.field "visibility", node.visibility.to_s
          json.field "has_doc", false
        when Crystal::ModuleDef
          raise "unsupported ModuleDef metadata" unless node.doc.nil?
          json.field "type_vars" do
            if values = node.type_vars
              json.array { values.each { |value| json.string(value) } }
            else
              json.null
            end
          end
          json.field "splat_index", node.splat_index
          json.field "visibility", node.visibility.to_s
          json.field "has_doc", false
        when Crystal::VisibilityModifier
          raise "unsupported VisibilityModifier metadata" unless node.doc.nil?
          json.field "modifier", node.modifier.to_s
          json.field "has_doc", false
        when Crystal::TypeDeclaration
          raise "unsupported TypeDeclaration metadata" unless node.doc.nil?
          json.field "has_doc", false
          json.field "has_value", !node.value.nil?
        when Crystal::Def
          unless node.double_splat.nil? && node.block_arg.nil? && node.doc.nil? && node.free_vars.nil?
            raise "unsupported Def metadata"
          end
          json.field "name", node.name
          json.field "has_receiver", !node.receiver.nil?
          json.field "abstract", node.abstract?
          json.field "assigns_special_var", node.assigns_special_var?
          json.field "block_arity", node.block_arity
          json.field "calls_initialize", node.calls_initialize?
          json.field "calls_previous_def", node.calls_previous_def?
          json.field "calls_super", node.calls_super?
          json.field "macro_def", node.macro_def?
          json.field "splat_index", node.splat_index
          json.field "uses_block_arg", node.uses_block_arg?
          json.field "visibility", node.visibility.to_s
          json.field "has_doc", false
          json.field "has_free_vars", false
        when Crystal::Arg
          unless node.parsed_annotations.nil? && node.doc.nil?
            raise "unsupported Arg metadata"
          end
          json.field "name", node.name
          json.field "external_name", node.external_name
          json.field "has_restriction", !node.restriction.nil?
          json.field "has_default_value", !node.default_value.nil?
          json.field "has_annotations", false
        when Crystal::Path
          json.field "names" { json.array { node.names.each { |name| json.string(name) } } }
          json.field "global", node.global?
          json.field "visibility", node.visibility.to_s
        when Crystal::Generic
          raise "Generic name is not a Path" unless node.name.is_a?(Crystal::Path)
          if counter.receiver_shorthand_block_projection
            raise "named generic arguments are outside this bounded receiver-shorthand projection" unless node.named_args.nil?
            json.field "suffix", node.suffix.to_s
            json.field "has_named_args", !node.named_args.nil?
            json.field "type_var_count", node.type_vars.size
          else
            raise "named generic arguments are outside this bounded full-file projection" unless node.named_args.nil?
            json.field "named_args_present", false
            json.field "suffix", node.suffix.to_s
          end
        when Crystal::Union
          json.field "parens", node.parens?
          json.field "singleton", node.singleton?
        when Crystal::IsA
          json.field "nil_check", node.nil_check?
        when Crystal::NilableCast
          raise "unprojected pin AST node #{node.class}" unless counter.receiver_shorthand_block_projection
        when Crystal::And, Crystal::Or, Crystal::Not
        when Crystal::Call
          unless node.block_arg.nil? && node.doc.nil?
            raise "unsupported Call metadata"
          end
          json.field "name", node.name
          json.field "name_size", node.name_size
          json.field "has_obj", !node.obj.nil?
          json.field "visibility", node.visibility.to_s
          json.field "global", node.global?
          json.field "expansion", node.expansion?
          json.field "args_in_brackets", node.args_in_brackets?
          json.field "has_parentheses", node.has_parentheses?
          json.field "has_named_args", !node.named_args.nil?
          json.field "has_block", !node.block.nil?
          json.field "has_block_arg", false
          json.field "has_doc", false
        when Crystal::NamedArgument
          unless node.doc.nil? && node.name_size == 0 &&
                 node.visibility == Crystal::Visibility::Public && node.name_location.nil?
            raise "unsupported NamedArgument inherited metadata"
          end
          json.field "name", node.name
        when Crystal::Expressions
          json.field "keyword", node.keyword.to_s
        when Crystal::Case
          json.field "has_subject", !node.cond.nil?
          json.field "when_count", node.whens.size
          json.field "has_else", !node.else.nil?
          json.field "exhaustive", node.exhaustive?
        when Crystal::When
          json.field "condition_count", node.conds.size
          json.field "exhaustive", node.exhaustive?
        when Crystal::Require
          json.field "string", node.string
        when Crystal::If
          json.field "ternary", node.ternary?
          json.field "else_location" { source_span_pin_emit_location(json, source, node.else_location) }
        when Crystal::Unless
          json.field "else_location" { source_span_pin_emit_location(json, source, node.else_location) }
        when Crystal::Return
        when Crystal::Break, Crystal::Next
          unless node.doc.nil? && node.name_size == 0 &&
                 node.visibility == Crystal::Visibility::Public && node.name_location.nil?
            raise "unsupported #{node.class} inherited metadata"
          end
        when Crystal::While
          unless node.doc.nil? && node.name_size == 0 &&
                 node.visibility == Crystal::Visibility::Public && node.name_location.nil?
            raise "unsupported While inherited metadata"
          end
        when Crystal::ProcLiteral
          unless node.doc.nil? && node.name_size == 0 &&
                 node.visibility == Crystal::Visibility::Public && node.name_location.nil?
            raise "unsupported ProcLiteral inherited metadata"
          end
        when Crystal::CharLiteral
          unless node.doc.nil? && node.name_size == 0 &&
                 node.visibility == Crystal::Visibility::Public && node.name_location.nil?
            raise "unsupported CharLiteral inherited metadata"
          end
          json.field "value" do
            json.object do
              json.field "$char", node.value.ord
            end
          end
        when Crystal::StringLiteral
          json.field "value", node.value
        when Crystal::BoolLiteral
          json.field "value", node.value
        when Crystal::HashLiteral
          json.field "entries_count", node.entries.size
          json.field "has_name", !node.name.nil?
          json.field "has_of", !node.of.nil?
        when Crystal::TupleLiteral
          json.field "elements_count", node.elements.size
        when Crystal::ArrayLiteral
          json.field "elements_count", node.elements.size
          json.field "has_name", !node.name.nil?
          json.field "has_of", !node.of.nil?
        when Crystal::InstanceVar, Crystal::ClassVar
          json.field "name", node.name
        when Crystal::Var
          raise "unsupported Var documentation" unless node.doc.nil?
          json.field "name", node.name
          json.field "has_doc", false
        when Crystal::Assign
          raise "unsupported Assign documentation" unless node.doc.nil?
          json.field "has_doc", false
        when Crystal::OpAssign
          unless node.doc.nil? && node.name_size == 0 && node.visibility == Crystal::Visibility::Public
            raise "unsupported OpAssign inherited metadata"
          end
          json.field "op", node.op
        when Crystal::Block
          call = node.call || raise "Block is not attached to a Call"
          attached_block = call.block || raise "Block owner Call has no block"
          raise "Block owner differs from its Call" unless attached_block.same?(node)
          if counter.receiver_shorthand_block_projection
            parent_call = parent.as?(Crystal::Call) || raise "Block is not emitted beneath its owner Call"
            raise "Block owner Call is not its AST parent" unless parent_call.same?(call)
            json.field "arg_count", node.args.size
            json.field "has_call", !node.call.nil?
            json.field "call_is_parent", parent_call.same?(call)
          else
            json.field "argument_count", node.args.size
          end
          json.field "splat_index" do
            if index = node.splat_index
              json.number(index)
            else
              json.null
            end
          end
          unless counter.receiver_shorthand_block_projection
            json.field "has_splat", !node.splat_index.nil?
          end
          json.field "has_unpacks", !node.unpacks.nil?
          json.field "unpack_indices" do
            json.array do
              if unpacks = node.unpacks
                unpacks.keys.sort.each { |index| json.number(index) }
              end
            end
          end
        when Crystal::NumberLiteral
          json.field "value", node.value
          json.field "number_kind", node.kind.to_s
        when Crystal::NilLiteral, Crystal::Self, Crystal::Nop
        else
          raise "unprojected pin AST node #{node.class}"
        end
      end
    end
    json.field "children" do
      json.array do
        case node
        when Crystal::ClassDef
          source_span_pin_emit_child(json, "name", node.name, source, counter)
          if superclass = node.superclass
            source_span_pin_emit_child(json, "superclass", superclass, source, counter)
          end
          source_span_pin_emit_child(json, "body", node.body, source, counter)
        when Crystal::ModuleDef
          source_span_pin_emit_child(json, "name", node.name, source, counter)
          source_span_pin_emit_child(json, "body", node.body, source, counter)
        when Crystal::VisibilityModifier
          source_span_pin_emit_child(json, "exp", node.exp, source, counter)
        when Crystal::TypeDeclaration
          source_span_pin_emit_child(json, "var", node.var, source, counter)
          source_span_pin_emit_child(json, "declared_type", node.declared_type, source, counter)
          if value = node.value
            source_span_pin_emit_child(json, "value", value, source, counter)
          end
        when Crystal::Def
          if receiver = node.receiver
            source_span_pin_emit_child(json, "receiver", receiver, source, counter)
          end
          node.args.each_with_index { |arg, index| source_span_pin_emit_child(json, "args[#{index}]", arg, source, counter) }
          if return_type = node.return_type
            source_span_pin_emit_child(json, "return_type", return_type, source, counter)
          end
          source_span_pin_emit_child(json, "body", node.body, source, counter)
        when Crystal::Arg
          if default_value = node.default_value
            source_span_pin_emit_child(json, "default_value", default_value, source, counter)
          end
          if restriction = node.restriction
            source_span_pin_emit_child(json, "restriction", restriction, source, counter)
          end
        when Crystal::Path, Crystal::InstanceVar, Crystal::ClassVar, Crystal::Var, Crystal::NumberLiteral, Crystal::BoolLiteral, Crystal::NilLiteral, Crystal::Self, Crystal::Nop
        when Crystal::Generic
          source_span_pin_emit_child(json, "name", node.name, source, counter)
          node.type_vars.each_with_index do |child, index|
            source_span_pin_emit_child(json, "type_vars[#{index}]", child, source, counter)
          end
        when Crystal::Union
          node.types.each_with_index do |child, index|
            source_span_pin_emit_child(json, "types[#{index}]", child, source, counter)
          end
        when Crystal::HashLiteral
          if name = node.name
            source_span_pin_emit_child(json, "name", name, source, counter)
          end
          node.entries.each_with_index do |entry, index|
            source_span_pin_emit_child(json, "entries[#{index}].key", entry.key, source, counter)
            source_span_pin_emit_child(json, "entries[#{index}].value", entry.value, source, counter)
          end
          if of = node.of
            source_span_pin_emit_child(json, "of.key", of.key, source, counter)
            source_span_pin_emit_child(json, "of.value", of.value, source, counter)
          end
        when Crystal::ArrayLiteral
          if name = node.name
            source_span_pin_emit_child(json, "name", name, source, counter)
          end
          node.elements.each_with_index do |element, index|
            source_span_pin_emit_child(json, "elements[#{index}]", element, source, counter)
          end
          if of = node.of
            source_span_pin_emit_child(json, "of", of, source, counter)
          end
        when Crystal::TupleLiteral
          node.elements.each_with_index do |element, index|
            source_span_pin_emit_child(json, "elements[#{index}]", element, source, counter)
          end
        when Crystal::And, Crystal::Or
          source_span_pin_emit_child(json, "left", node.left, source, counter)
          source_span_pin_emit_child(json, "right", node.right, source, counter)
        when Crystal::Call
          if object = node.obj
            source_span_pin_emit_child(json, "obj", object, source, counter)
          end
          node.args.each_with_index { |arg, index| source_span_pin_emit_child(json, "args[#{index}]", arg, source, counter) }
          if named_args = node.named_args
            named_args.each_with_index do |arg, index|
              source_span_pin_emit_child(json, "named_args[#{index}]", arg, source, counter)
            end
          end
          if block = node.block
            source_span_pin_emit_child(json, "block", block, source, counter, node)
          end
        when Crystal::NamedArgument
          source_span_pin_emit_child(json, "value", node.value, source, counter)
        when Crystal::Not
          source_span_pin_emit_child(json, "exp", node.exp, source, counter)
        when Crystal::IsA
          source_span_pin_emit_child(json, "obj", node.obj, source, counter)
          source_span_pin_emit_child(json, "const", node.const, source, counter)
        when Crystal::NilableCast
          raise "unprojected pin AST child owner #{node.class}" unless counter.receiver_shorthand_block_projection
          source_span_pin_emit_child(json, "obj", node.obj, source, counter)
          source_span_pin_emit_child(json, "to", node.to, source, counter)
        when Crystal::Expressions
          node.expressions.each_with_index do |child, index|
            source_span_pin_emit_child(json, "expressions[#{index}]", child, source, counter)
          end
        when Crystal::Case
          if cond = node.cond
            source_span_pin_emit_child(json, "cond", cond, source, counter)
          end
          node.whens.each_with_index do |when_node, index|
            source_span_pin_emit_child(json, "whens[#{index}]", when_node, source, counter)
          end
          if else_node = node.else
            source_span_pin_emit_child(json, "else", else_node, source, counter)
          end
        when Crystal::When
          node.conds.each_with_index do |condition, index|
            source_span_pin_emit_child(json, "conds[#{index}]", condition, source, counter)
          end
          source_span_pin_emit_child(json, "body", node.body, source, counter)
        when Crystal::ProcLiteral
          source_span_pin_emit_child(json, "def", node.def, source, counter)
        when Crystal::Require, Crystal::StringLiteral, Crystal::CharLiteral
        when Crystal::If, Crystal::Unless
          source_span_pin_emit_child(json, "cond", node.cond, source, counter)
          source_span_pin_emit_child(json, "then", node.then, source, counter)
          source_span_pin_emit_child(json, "else", node.else, source, counter)
        when Crystal::While
          source_span_pin_emit_child(json, "cond", node.cond, source, counter)
          source_span_pin_emit_child(json, "body", node.body, source, counter)
        when Crystal::Return, Crystal::Break, Crystal::Next
          if exp = node.exp
            source_span_pin_emit_child(json, "exp", exp, source, counter)
          end
        when Crystal::Assign
          source_span_pin_emit_child(json, "target", node.target, source, counter)
          source_span_pin_emit_child(json, "value", node.value, source, counter)
        when Crystal::OpAssign
          source_span_pin_emit_child(json, "target", node.target, source, counter)
          source_span_pin_emit_child(json, "value", node.value, source, counter)
        when Crystal::Block
          node.args.each_with_index do |arg, index|
            source_span_pin_emit_child(json, "args[#{index}]", arg, source, counter)
          end
          source_span_pin_emit_child(json, "body", node.body, source, counter)
          if unpacks = node.unpacks
            unpacks.keys.sort.each do |index|
              source_span_pin_emit_child(json, "unpacks[#{index}]", unpacks[index], source, counter)
            end
          end
        else
          raise "unprojected pin AST child owner #{node.class}"
        end
      end
    end
  end
end

receiver_shorthand_block_projection = false
source_path = if ARGV.size == 1
                ARGV[0]
              elsif ARGV.size == 2
                selector = ARGV[0]
                unless selector == "--receiver-shorthand-block-projection-v1"
                  raise "unknown source-span Pin profile selector #{selector}"
                end
                receiver_shorthand_block_projection = true
                ARGV[1]
              else
                raise "expected one complete source path or an explicit receiver-shorthand projection selector and source path"
              end
source_string = File.read(source_path)
source_bytes = source_string.to_slice
raise "source exceeds the 65536-byte full-file capture bound" if source_bytes.size > 65_536
source = source_string
raise "source is not valid UTF-8" unless source.valid_encoding?

# Crystal lexer columns count Unicode scalar values; output offsets are UTF-8 bytes.
raise "UTF-8 coordinate self-check failed" unless source_span_pin_byte_offset("aéz", 1, 3) == 3
utf8_control_source = "x = \"é\"; foo"
utf8_control_ast = Crystal::Parser.parse(utf8_control_source, nil, [Set(String).new])
utf8_control_expressions = utf8_control_ast.as?(Crystal::Expressions) || raise "UTF-8 Pin coordinate control did not produce Expressions"
utf8_control_node = utf8_control_expressions.expressions[1]? || raise "UTF-8 Pin coordinate control lost its second statement"
utf8_control_location = utf8_control_node.location || raise "UTF-8 Pin coordinate control has no location"
raise "Pin location columns are not Unicode-scalar based" unless utf8_control_location.line_number == 1 && utf8_control_location.column_number == 10
raise "UTF-8 Pin coordinate control mapped to the wrong byte" unless source_span_pin_byte_offset(utf8_control_source, utf8_control_location) == 10

ast = Crystal::Parser.parse(source, nil, [Set(String).new])
counter = SourceSpanPinNodeCounter.new(receiver_shorthand_block_projection)
ast_json = JSON.build do |json|
  source_span_pin_emit_node(json, ast, source, counter)
end

output = JSON.build do |json|
  json.object do
    json.field "schema", 1
    if receiver_shorthand_block_projection
      json.field "profile", "source-span-receiver-shorthand-block-pin-ast-v1"
      json.field "projection_profile", "receiver-shorthand-block-projection-v1"
    else
      json.field "profile", "source-span-full-file-pin-ast-v1"
    end
    json.field "source_sha256", Digest::SHA256.hexdigest(source_bytes)
    json.field "source_bytes", source_bytes.size
    json.field "pin" do
      json.object do
        json.field "version", "1.21.1"
        json.field "commit", "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
        json.field "tree", "730a7bb495489de56f9d9681e2f6fbcf86d64794"
        json.field "parse_mode", "Normal"
        json.field "eof_checked", true
      end
    end
    json.field "root_kind", ast.class.name
    json.field "node_count", counter.value
    json.field "ast" { JSON.parse(ast_json).to_json(json) }
  end
end
puts output
