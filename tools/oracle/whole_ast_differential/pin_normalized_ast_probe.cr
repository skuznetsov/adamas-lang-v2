require "compiler/crystal/syntax"
require "digest/sha256"
require "json"

class ProjectionUnsupported < Exception
  getter reason : String

  def initialize(@reason : String)
    super(@reason)
  end
end

RECORD_SCHEMA            = "common-control-ast-record/v3"
MANIFEST_SCHEMA          = "common-control-ast-diff/v2"
BLOCK_PARAMETER_KEYWORDS = {
  "abstract", "alias", "alignof", "annotation", "as", "as?", "asm",
  "begin", "break", "case", "class", "def", "do", "else", "elsif",
  "end", "ensure", "enum", "extend", "false", "for", "fun", "if",
  "in", "include", "instance_alignof", "instance_sizeof", "is_a?", "lib",
  "macro", "module", "next", "nil", "nil?", "of", "offsetof", "out",
  "pointerof", "private", "protected", "require", "rescue", "responds_to?",
  "return", "select", "self", "sizeof", "struct", "super", "then", "true",
  "type", "typeof", "uninitialized", "union", "unless", "until", "verbatim",
  "when", "while", "with", "yield",
}
DEFINITION_PARAMETER_KEYWORDS = [
  "annotation", "as", "as?", "do", "else", "elsif", "ensure", "for", "is_a?", "nil?",
  "of", "rescue", "responds_to?", "super", "then", "type", "uninitialized", "union", "verbatim", "when",
]

def jstr(value : String) : JSON::Any
  JSON::Any.new(value)
end

def jbool(value : Bool) : JSON::Any
  JSON::Any.new(value)
end

def jint(value : Int64) : JSON::Any
  JSON::Any.new(value)
end

def jarr(values : Array(JSON::Any)) : JSON::Any
  JSON::Any.new(values)
end

def jnode(tag : String, values : Hash(String, JSON::Any) = {} of String => JSON::Any) : JSON::Any
  fields = {"tag" => jstr(tag)} of String => JSON::Any
  values.each { |key, value| fields[key] = value }
  JSON::Any.new(fields)
end

def jrecord(values : Hash(String, JSON::Any)) : JSON::Any
  fields = {"schema" => jstr(RECORD_SCHEMA)} of String => JSON::Any
  values.each { |key, value| fields[key] = value }
  JSON::Any.new(fields)
end

def canonical_i32_decimal?(text : String) : Bool
  return false unless text.matches?(/\A(?:0|[1-9][0-9]*)\z/)
  return false if text.size > 10
  return false if text.size == 10 && text > "2147483647"
  true
end

def simple_block_parameter_name?(name : String) : Bool
  return false if name.empty? || name == "_" || BLOCK_PARAMETER_KEYWORDS.includes?(name) || name.ends_with?('?') || name.ends_with?('!')
  characters = name.chars
  first = characters.first.ord
  return false unless (first >= 0x61 && first <= 0x7a) || first == 0x5f || first > 0x9f
  characters[1..].all? do |character|
    codepoint = character.ord
    (codepoint >= 0x41 && codepoint <= 0x5a) || (codepoint >= 0x61 && codepoint <= 0x7a) ||
      codepoint == 0x5f || (codepoint >= 0x30 && codepoint <= 0x39) || codepoint > 0x9f
  end
end

def simple_definition_parameter_name?(name : String) : Bool
  DEFINITION_PARAMETER_KEYWORDS.includes?(name) || simple_block_parameter_name?(name)
end

def simple_instance_variable_name?(name : String) : Bool
  return false unless name.starts_with?('@') && name.bytesize > 1
  characters = name.byte_slice(1, name.bytesize - 1).chars
  return false if characters.empty?
  first = characters.first.ord
  return false unless (first >= 0x61 && first <= 0x7a) || first == 0x5f || first > 0x9f
  characters[1..].all? do |character|
    codepoint = character.ord
    (codepoint >= 0x41 && codepoint <= 0x5a) || (codepoint >= 0x61 && codepoint <= 0x7a) ||
      codepoint == 0x5f || (codepoint >= 0x30 && codepoint <= 0x39) || codepoint > 0x9f
  end
end

def simple_class_variable_name?(name : String) : Bool
  name.starts_with?("@@") && simple_instance_variable_name?(name.byte_slice(1, name.bytesize - 1))
end

def normalize_sequence(nodes : Array(Crystal::ASTNode), source : String) : JSON::Any
  case nodes.size
  when 0
    jnode("nop")
  when 1
    normalize(nodes.first, source)
  else
    jnode("seq", {"items" => jarr(nodes.map { |node| normalize(node, source) })})
  end
end

def normalize_op_assignment_target(node : Crystal::ASTNode, source : String) : JSON::Any
  case node
  when Crystal::Var, Crystal::InstanceVar
    normalize(node, source)
  when Crystal::ClassVar
    name = node.name
    unless simple_class_variable_name?(name)
      raise ProjectionUnsupported.new("OpAssign ClassVar is outside the simple source-name subset")
    end
    jnode("class_var", {"name" => jstr(name)})
  when Crystal::Call
    normalized = normalize(node, source)
    unless normalized["tag"].as_s == "call" && normalized["form"].as_s == "index_read"
      raise ProjectionUnsupported.new("OpAssign Call target is not an ordinary index read")
    end
    normalized
  else
    raise ProjectionUnsupported.new("OpAssign target is outside the Var, InstanceVar, ClassVar, or index-read subset")
  end
end

def normalize_block_body(body : Crystal::ASTNode, source : String) : JSON::Any
  if expressions = body.as?(Crystal::Expressions)
    unless expressions.keyword == Crystal::Expressions::Keyword::None
      raise ProjectionUnsupported.new("Block body Expressions has a nondefault keyword")
    end
    normalize_sequence(expressions.expressions, source)
  else
    normalize(body, source)
  end
end

def normalize_type_path(node : Crystal::ASTNode) : JSON::Any
  unless path = node.as?(Crystal::Path)
    raise ProjectionUnsupported.new("type name is not a Path")
  end
  unless !path.names.empty? && path.names.all? { |name| !name.empty? } && path.visibility == Crystal::Visibility::Public
    raise ProjectionUnsupported.new("Path has unsupported names or visibility")
  end
  jnode("type_path", {
    "absolute" => jbool(path.global?),
    "segments" => jarr(path.names.map { |name| jstr(name) }),
  })
end

def normalize_prefix_loop(node : Crystal::While | Crystal::Until, polarity : String, source : String) : JSON::Any
  jnode("prefix_loop", {
    "polarity"  => jstr(polarity),
    "condition" => normalize(node.cond, source),
    "body"      => normalize_block_body(node.body, source),
  })
end

def normalize_control_transfer(node : Crystal::ControlExpression, kind : String, source : String) : JSON::Any
  value = node.exp ? normalize(node.exp.not_nil!, source) : JSON::Any.new(nil)
  jnode("control_transfer", {"kind" => jstr(kind), "value" => value})
end

def normalize_exception_handler(node : Crystal::ExceptionHandler, source : String) : JSON::Any
  raise ProjectionUnsupported.new("suffix ExceptionHandler is outside the explicit/implicit subset") if node.suffix
  rescues = (node.rescues || [] of Crystal::Rescue).map do |arm|
    types : JSON::Any = JSON::Any.new(nil)
    if path_nodes = arm.types
      unless !path_nodes.empty? && path_nodes.all? { |type_node| type_node.is_a?(Crystal::Path) }
        raise ProjectionUnsupported.new("Rescue types are not an ordered nonempty Path list")
      end
      types = jarr(path_nodes.map { |type_node| normalize_type_path(type_node) })
    end
    jnode("rescue_arm", {
      "types"  => types,
      "binder" => arm.name ? jstr(arm.name.not_nil!) : JSON::Any.new(nil),
      "body"   => normalize(arm.body, source),
    })
  end
  else_value = node.else ? jnode("exception_else", {"body" => normalize(node.else.not_nil!, source)}) : JSON::Any.new(nil)
  ensure_value = node.ensure ? jnode("exception_ensure", {"body" => normalize(node.ensure.not_nil!, source)}) : JSON::Any.new(nil)
  unless !rescues.empty? || node.ensure
    raise ProjectionUnsupported.new("ExceptionHandler has no rescue or ensure clause")
  end
  jnode("exception_handler", {
    "form"      => jstr(node.implicit ? "implicit" : "explicit"),
    "protected" => normalize(node.body, source),
    "rescues"   => jarr(rescues),
    "else"      => else_value,
    "ensure"    => ensure_value,
  })
end

def normalize_definition_parameter(argument : Crystal::Arg, require_type : Bool) : JSON::Any
  restriction = argument.restriction
  annotations_empty = argument.parsed_annotations.nil? || argument.parsed_annotations.not_nil!.empty?
  unless simple_definition_parameter_name?(argument.name) && argument.external_name == argument.name &&
         argument.default_value.nil? && annotations_empty &&
         (restriction.nil? || restriction.is_a?(Crystal::Path)) && (!require_type || !restriction.nil?)
    raise ProjectionUnsupported.new("Def parameter is outside the simple-name optional-Path subset")
  end

  type : JSON::Any = JSON::Any.new(nil)
  if restriction
    type = normalize_type_path(restriction)
  end
  jnode("parameter", {"name" => jstr(argument.name), "type" => type})
end

def normalize_method_definition(node : Crystal::Def, source : String, visibility : String? = nil) : JSON::Any
  unless node.receiver.nil? && node.block_arg.nil? && node.double_splat.nil? &&
         node.splat_index.nil? && node.free_vars.nil? && node.block_arity.nil? &&
         !node.macro_def? && !node.abstract? && node.visibility == Crystal::Visibility::Public
    raise ProjectionUnsupported.new("Def is outside the receiver-free simple-signature subset")
  end
  parameters = node.args.map { |argument| normalize_definition_parameter(argument, false) }
  return_type : JSON::Any = JSON::Any.new(nil)
  if declared_return = node.return_type
    return_type = normalize_type_path(declared_return)
  end
  fields = {
    "name"      => jstr(node.name),
    "signature" => jnode("method_signature", {
      "parameters"  => jarr(parameters),
      "return_type" => return_type,
    }),
    "body" => jnode("method_body", {"value" => normalize(node.body, source)}),
  }
  fields["visibility"] = jstr(visibility.not_nil!) if visibility
  jnode("method_def", fields)
end

def normalize_function_definition(node : Crystal::Def, source : String) : JSON::Any
  unless node.receiver.nil? && node.block_arg.nil? && node.double_splat.nil? &&
         node.return_type && node.splat_index.nil? && node.free_vars.nil? && node.block_arity.nil? &&
         !node.macro_def? && !node.abstract? && node.visibility == Crystal::Visibility::Public
    raise ProjectionUnsupported.new("typed Def is outside the top-level simple-parameter subset")
  end
  parameters = node.args.map { |argument| normalize_definition_parameter(argument, true) }
  jnode("function_def", {
    "name"      => jstr(node.name),
    "signature" => jnode("function_signature", {
      "parameters"  => jarr(parameters),
      "return_type" => normalize_type_path(node.return_type.not_nil!),
    }),
    "body" => jnode("function_body", {"value" => normalize(node.body, source)}),
  })
end

def normalize_class_definition(node : Crystal::ClassDef, source : String) : JSON::Any
  unless node.superclass.nil? && node.type_vars.nil? && !node.abstract? && !node.struct? &&
         node.splat_index.nil? && node.visibility == Crystal::Visibility::Public
    raise ProjectionUnsupported.new("ClassDef is outside the plain class-body subset")
  end
  members = case body = node.body
            when Crystal::Expressions
              unless body.keyword == Crystal::Expressions::Keyword::None
                raise ProjectionUnsupported.new("class body Expressions has a nondefault keyword")
              end
              body.expressions
            else
              [body] of Crystal::ASTNode
            end
  unless !members.empty? && members.all? { |member| member.is_a?(Crystal::Def) || member.is_a?(Crystal::VisibilityModifier) }
    raise ProjectionUnsupported.new("ClassDef contains a non-method or empty member list")
  end
  jnode("class_def", {
    "name" => normalize_type_path(node.name),
    "body" => jnode("class_body", {
      "members" => jarr(members.map { |member| normalize_method_member(member, source) }),
    }),
  })
end

def normalize_method_member(node : Crystal::ASTNode, source : String) : JSON::Any
  case node
  when Crystal::Def
    normalize_method_definition(node, source)
  when Crystal::VisibilityModifier
    normalize_visibility_modifier(node, source)
  else
    raise ProjectionUnsupported.new("method member is outside the simple definition subset")
  end
end

def normalize_visibility_modifier(node : Crystal::VisibilityModifier, source : String) : JSON::Any
  visibility = case node.modifier
               when Crystal::Visibility::Private   then "private"
               when Crystal::Visibility::Protected then "protected"
               else                                     raise ProjectionUnsupported.new("visibility modifier is outside the private/protected subset")
               end
  definition = node.exp.as?(Crystal::Def) || raise ProjectionUnsupported.new("visibility modifier does not wrap a method definition")
  normalize_method_definition(definition, source, visibility)
end

def normalize_root(node : Crystal::ASTNode, source : String) : JSON::Any
  normalized = normalize(node, source)
  jnode("root", {"kind" => jstr(normalized["tag"].as_s), "value" => normalized})
end

def append_interpolation_piece(pieces : Array(JSON::Any), piece : JSON::Any) : Nil
  if piece["tag"].as_s == "string"
    text = piece["value"].as_s
    return if text.empty?
    if previous = pieces.last?
      if previous["tag"].as_s == "string"
        pieces.pop
        pieces << jnode("string", {"value" => jstr(previous["value"].as_s + text)})
        return
      end
    end
  end
  pieces << piece
end

def normalize_interpolation(expressions : Array(Crystal::ASTNode), source : String) : JSON::Any
  pieces = [] of JSON::Any
  expressions.each do |expression|
    append_interpolation_piece(pieces, normalize(expression, source))
  end
  if pieces.all? { |piece| piece["tag"].as_s == "string" }
    return jnode("string", {"value" => jstr(pieces.map { |piece| piece["value"].as_s }.join)})
  end
  jnode("interpolated", {"pieces" => jarr(pieces)})
end

def normalize_call_block(block : Crystal::Block, owner : Crystal::Call, source : String) : JSON::Any
  unless block.call && block.call.not_nil!.same?(owner) && block.splat_index.nil? && block.unpacks.nil?
    raise ProjectionUnsupported.new("Block is detached, splatted, or unpacked")
  end

  seen_parameters = [] of String
  parameters = block.args.map do |argument|
    name = argument.name
    unless simple_block_parameter_name?(name) && !seen_parameters.includes?(name)
      raise ProjectionUnsupported.new("Block parameter is not a distinct simple named Var")
    end
    seen_parameters << name
    jstr(name)
  end

  jnode("block", {
    "parameters" => jarr(parameters),
    "body"       => normalize_block_body(block.body, source),
  })
end

def source_position_for_location(source : String, location : Crystal::Location?) : Tuple(Int32, Int32)?
  return unless location

  line = 1
  column = 1
  byte_offset = 0
  source.each_char do |character|
    if line == location.line_number && column == location.column_number
      return {byte_offset, character.to_s.bytesize}
    end
    if character == '\n'
      line += 1
      column = 1
    else
      column += 1
    end
    byte_offset += character.to_s.bytesize
  end
  nil
end

def lexer_trivia_only?(text : String) : Bool
  in_comment = false
  text.each_char do |character|
    if in_comment
      in_comment = false if character == '\n'
    elsif character == '#'
      in_comment = true
    elsif !character.ascii_whitespace?
      return false
    end
  end
  true
end

def ordinary_receiver_method_name?(name : String) : Bool
  characters = name.chars
  return false if characters.empty?
  characters.pop if characters.last == '?' || characters.last == '!'
  return false if characters.empty?

  identifier_start = ->(character : Char) {
    character.ascii_letter? || character == '_' || character.ord > 0x9f
  }
  identifier_part = ->(character : Char) {
    identifier_start.call(character) || character.ascii_number?
  }

  return false unless identifier_start.call(characters.first)
  characters.skip(1).all? { |character| identifier_part.call(character) }
end

def receiver_method_separator_only?(text : String) : Bool
  in_comment = false
  saw_dot = false
  text.each_char do |character|
    if in_comment
      in_comment = false if character == '\n'
    elsif character == '#'
      in_comment = true
    elsif character == '.'
      return false if saw_dot
      saw_dot = true
    elsif !character.ascii_whitespace?
      return false
    end
  end
  saw_dot
end

def receiver_command_arguments_source_owned?(node : Crystal::Call, receiver : Crystal::ASTNode, source : String) : Bool
  name_bytesize = node.name.bytesize
  return false unless node.name_size > 0 && node.name_size == node.name.size &&
                      ordinary_receiver_method_name?(node.name)

  receiver_end = source_position_for_location(source, receiver.end_location)
  name_start = source_position_for_location(source, node.name_location)
  return false unless receiver_end && name_start

  receiver_end_offset, receiver_end_width = receiver_end.not_nil!
  name_offset, _name_width = name_start.not_nil!
  separator_start = receiver_end_offset + receiver_end_width
  return false if separator_start > name_offset || name_bytesize > source.bytesize - name_offset
  return false unless source.byte_slice(name_offset, name_bytesize) == node.name

  separator = source.byte_slice(separator_start, name_offset - separator_start)
  receiver_method_separator_only?(separator)
end

def compact_empty_index_source_owned?(node : Crystal::Call, source : String) : Bool
  return false unless node.name == "[]" && node.name_size == 0 && !node.obj.nil? && node.args.empty? &&
                      !node.args_in_brackets? && !node.has_parentheses? && node.block.nil?

  receiver = node.obj.not_nil!
  receiver_end = source_position_for_location(source, receiver.end_location)
  name_start = source_position_for_location(source, node.name_location)
  call_end = source_position_for_location(source, node.end_location)
  return false unless receiver_end && name_start && call_end

  receiver_end_offset, receiver_end_width = receiver_end.not_nil!
  name_offset, _name_width = name_start.not_nil!
  call_end_offset, _call_end_width = call_end.not_nil!
  return false if receiver_end_offset + receiver_end_width > name_offset
  return false unless source.byte_slice(name_offset, 2) == "[]"
  return false unless call_end_offset == name_offset + 1

  gap = source.byte_slice(receiver_end_offset + receiver_end_width, name_offset - receiver_end_offset - receiver_end_width)
  lexer_trivia_only?(gap)
end

def normalize_call(node : Crystal::Call, source : String) : JSON::Any
  unless node.block_arg.nil? && node.named_args.nil? && !node.global? &&
         !node.expansion? && node.visibility == Crystal::Visibility::Public
    raise ProjectionUnsupported.new("Call has named, global, expansion, block-arg, or nonpublic metadata")
  end

  block_value : JSON::Any = JSON::Any.new(nil)
  if block = node.block
    block_value = normalize_call_block(block, node, source)
  end

  if node.args_in_brackets?
    raise ProjectionUnsupported.new("index read cannot carry an attached block in this subset") if node.block
    unless (node.name == "[]" || node.name == "[]?") && !node.obj.nil?
      raise ProjectionUnsupported.new("bracket Call is outside the selected index-read forms")
    end
    return jnode("call", {
      "form"     => jstr(node.name == "[]" ? "index_read" : "index_read_safe"),
      "name"     => jstr(node.name),
      "receiver" => normalize(node.obj.not_nil!, source),
      "args"     => jarr(node.args.map { |argument| normalize(argument, source) }),
      "block"    => block_value,
    })
  end

  if receiver = node.obj
    if node.name == "[]" || node.name == "[]?"
      unless node.name == "[]" && compact_empty_index_source_owned?(node, source)
        raise ProjectionUnsupported.new("non-index Call cannot use a reserved index name")
      end
      return jnode("call", {
        "form"     => jstr("index_read"),
        "name"     => jstr("[]"),
        "receiver" => normalize(receiver, source),
        "args"     => jarr([] of JSON::Any),
        "block"    => block_value,
      })
    end
    form = if node.args.empty?
             node.has_parentheses? ? "receiver_parenthesized" : "receiver"
           elsif node.has_parentheses?
             "receiver_parenthesized"
           else
             unless receiver_command_arguments_source_owned?(node, receiver, source)
               raise ProjectionUnsupported.new("receiver command call is not a source-authenticated ordinary selector")
             end
             "receiver_command_arguments"
           end
    return jnode("call", {
      "form"     => jstr(form),
      "name"     => jstr(node.name),
      "receiver" => normalize(receiver, source),
      "args"     => jarr(node.args.map { |argument| normalize(argument, source) }),
      "block"    => block_value,
    })
  end

  if node.name == "[]" || node.name == "[]?"
    raise ProjectionUnsupported.new("non-index Call cannot use a reserved index name")
  end

  if node.args.empty? && !node.has_parentheses?
    return jnode("call", {
      "form"     => jstr("implicit"),
      "name"     => jstr(node.name),
      "receiver" => JSON::Any.new(nil),
      "args"     => jarr([] of JSON::Any),
      "block"    => block_value,
    })
  end

  unless node.has_parentheses?
    unless !node.args.empty?
      raise ProjectionUnsupported.new("implicit-argument Call has no positional arguments")
    end
    return jnode("call", {
      "form"     => jstr("implicit_arguments"),
      "name"     => jstr(node.name),
      "receiver" => JSON::Any.new(nil),
      "args"     => jarr(node.args.map { |argument| normalize(argument, source) }),
      "block"    => block_value,
    })
  end
  jnode("call", {
    "form"     => jstr("parenthesized_direct"),
    "name"     => jstr(node.name),
    "receiver" => JSON::Any.new(nil),
    "args"     => jarr(node.args.map { |argument| normalize(argument, source) }),
    "block"    => block_value,
  })
end

def normalize(node : Crystal::ASTNode, source : String) : JSON::Any
  case node
  when Crystal::ClassDef
    normalize_class_definition(node, source)
  when Crystal::VisibilityModifier
    normalize_visibility_modifier(node, source)
  when Crystal::Def
    if node.return_type
      normalize_function_definition(node, source)
    else
      normalize_method_definition(node, source)
    end
  when Crystal::ExceptionHandler
    normalize_exception_handler(node, source)
  when Crystal::Assign
    jnode("assign", {
      "target" => normalize(node.target, source),
      "value"  => normalize(node.value, source),
    })
  when Crystal::OpAssign
    op = node.op
    unless op == "+" || op == "-" || op == "*"
      raise ProjectionUnsupported.new("OpAssign operator is outside the selected +, -, * stems")
    end
    jnode("op_assign", {
      "target" => normalize_op_assignment_target(node.target, source),
      "op"     => jstr(op),
      "value"  => normalize(node.value, source),
    })
  when Crystal::MultiAssign
    targets = node.targets
    values = node.values
    unless targets.size >= 2 && targets.all? { |target| target.is_a?(Crystal::Var) || target.is_a?(Crystal::InstanceVar) } &&
           (values.size == 1 || values.size == targets.size)
      raise ProjectionUnsupported.new("MultiAssign is outside the Var/InstanceVar target and one-or-matched-value subset")
    end
    jnode("multi_assign", {
      "targets" => jarr(targets.map { |target| normalize(target, source) }),
      "values"  => jarr(values.map { |value| normalize(value, source) }),
    })
  when Crystal::Nop
    jnode("nop")
  when Crystal::NumberLiteral
    text = node.value
    unless node.kind == Crystal::NumberKind::I32 && canonical_i32_decimal?(text)
      raise ProjectionUnsupported.new("number is outside the unsuffixed decimal i32 subset")
    end
    jnode("number", {"text" => jstr(text), "kind" => jstr("i32")})
  when Crystal::BoolLiteral
    jnode("bool", {"value" => jbool(node.value)})
  when Crystal::Var
    jnode("var", {"name" => jstr(node.name)})
  when Crystal::InstanceVar
    name = node.name
    unless simple_instance_variable_name?(name)
      raise ProjectionUnsupported.new("InstanceVar is outside the simple source-name subset")
    end
    jnode("instance_var", {"name" => jstr(name)})
  when Crystal::StringLiteral
    jnode("string", {"value" => jstr(node.value)})
  when Crystal::StringInterpolation
    normalize_interpolation(node.expressions, source)
  when Crystal::RangeLiteral
    jnode("range_literal", {
      "exclusive" => jbool(node.exclusive?),
      "left"      => normalize(node.from, source),
      "right"     => normalize(node.to, source),
    })
  when Crystal::ArrayLiteral
    raise ProjectionUnsupported.new("named ArrayLiteral is outside the selected projection") if node.name
    if node.elements.empty? && node.of.nil?
      raise ProjectionUnsupported.new("empty ArrayLiteral requires an element type")
    end
    element_type = node.of ? normalize_type_path(node.of.not_nil!) : JSON::Any.new(nil)
    jnode("array_literal", {
      "elements"     => jarr(node.elements.map { |element| normalize(element, source) }),
      "element_type" => element_type,
    })
  when Crystal::And
    jnode("and", {"left" => normalize(node.left, source), "right" => normalize(node.right, source)})
  when Crystal::Or
    jnode("or", {"left" => normalize(node.left, source), "right" => normalize(node.right, source)})
  when Crystal::Expressions
    case node.keyword
    when Crystal::Expressions::Keyword::None
      jnode("seq", {"items" => jarr(node.expressions.map { |child| normalize(child, source) })})
    when Crystal::Expressions::Keyword::Paren
      raise ProjectionUnsupported.new("parenthesized expression has unexpected arity") unless node.expressions.size == 1
      jnode("group", {"value" => normalize(node.expressions.first, source)})
    else
      raise ProjectionUnsupported.new("unsupported Expressions keyword")
    end
  when Crystal::While
    normalize_prefix_loop(node, "while", source)
  when Crystal::Until
    normalize_prefix_loop(node, "until", source)
  when Crystal::Return
    normalize_control_transfer(node, "return", source)
  when Crystal::Break
    normalize_control_transfer(node, "break", source)
  when Crystal::Next
    normalize_control_transfer(node, "next", source)
  when Crystal::PointerOf
    jnode("pointer_of", {"expression" => normalize(node.exp, source)})
  when Crystal::Call
    normalize_call(node, source)
  when Crystal::If
    jnode("if", {
      "condition" => normalize(node.cond, source),
      "then"      => normalize(node.then, source),
      "else"      => node.else ? normalize(node.else.not_nil!, source) : jnode("nop"),
      "ternary"   => jbool(node.ternary?),
    })
  when Crystal::Unless
    jnode("unless", {
      "condition" => normalize(node.cond, source),
      "then"      => normalize(node.then, source),
      "else"      => node.else ? normalize(node.else.not_nil!, source) : jnode("nop"),
    })
  when Crystal::Case
    raise ProjectionUnsupported.new("subjectless or empty Case is outside this subset") if node.cond.nil? || node.whens.empty? || node.exhaustive?
    arms = [] of JSON::Any
    node.whens.each do |arm|
      raise ProjectionUnsupported.new("exhaustive When is outside this subset") if arm.exhaustive?
      arms << jnode("when", {
        "conditions" => jarr(arm.conds.map { |condition| normalize(condition, source) }),
        "body"       => normalize(arm.body, source),
      })
    end
    else_value = node.else ? normalize(node.else.not_nil!, source) : jnode("nop")
    jnode("case", {
      "subject" => normalize(node.cond.not_nil!, source),
      "whens"   => jarr(arms),
      "else"    => else_value,
    })
  else
    raise ProjectionUnsupported.new("unmapped Pin AST node: #{node.class}")
  end
end

def authenticated_source(manifest_row : JSON::Any, fixture_root : String) : {String, String}
  id = manifest_row["id"].as_s
  relative = manifest_row["path"].as_s
  if relative.starts_with?("/") || relative.split('/').any? { |part| part == ".." || part.empty? }
    raise "unsafe fixture path for #{id}"
  end
  source = File.read(File.join(fixture_root, relative))
  expected_bytes = manifest_row["bytes"].as_i64
  expected_sha = manifest_row["sha256"].as_s
  actual_sha = Digest::SHA256.hexdigest(source)
  unless source.bytesize == expected_bytes && actual_sha == expected_sha
    raise "fixture authentication failed for #{id}"
  end
  {id, source}
end

abort "usage: pin_normalized_ast_probe MANIFEST FIXTURE_ROOT" unless ARGV.size == 2
manifest = JSON.parse(File.read(ARGV[0]))
raise "unexpected manifest schema" unless manifest["schema"].as_s == MANIFEST_SCHEMA
rows = manifest["fixtures"].as_a
raise "manifest fixture roster must be nonempty" if rows.empty?
rows.each do |row|
  id, source = authenticated_source(row, ARGV[1])
  digest = Digest::SHA256.hexdigest(source)
  begin
    ast = Crystal::Parser.parse(source)
    begin
      normalized = normalize_root(ast, source)
      puts jrecord({"fixture" => jstr(id), "parser_status" => jstr("ast"), "source_sha256" => jstr(digest), "projection_status" => jstr("mapped"), "normalized" => normalized}).to_json
    rescue error : ProjectionUnsupported
      puts jrecord({"fixture" => jstr(id), "parser_status" => jstr("ast"), "source_sha256" => jstr(digest), "projection_status" => jstr("incomparable"), "projection_error" => jstr(error.reason)}).to_json
    end
  rescue error : Crystal::SyntaxException
    puts jrecord({"fixture" => jstr(id), "parser_status" => jstr("syntax_error"), "source_sha256" => jstr(digest), "message" => jstr(error.message || "syntax error"), "line" => JSON::Any.new(error.line_number), "column" => JSON::Any.new(error.column_number)}).to_json
  end
end
