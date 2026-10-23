require "adamas_v2"
require "digest/sha256"
require "json"

include AdamasV2

class ProjectionUnsupported < Exception
  getter reason : String

  def initialize(@reason : String)
    super(@reason)
  end
end

RECORD_SCHEMA                 = "common-control-ast-record/v3"
MANIFEST_SCHEMA               = "common-control-ast-diff/v2"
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

def source_text(revision : SourceRevision, node : SyntaxNode) : String
  String.new(revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

def resolved_children(tree : SyntaxTree, node : SyntaxNode) : Array(SyntaxNode)
  node.children.map { |ref| tree.resolve(ref) }
end

def normalize_body(tree : SyntaxTree, nodes : Array(SyntaxNode)) : JSON::Any
  case nodes.size
  when 0
    jnode("nop")
  when 1
    normalize(tree, nodes.first)
  else
    jnode("seq", {"items" => jarr(nodes.map { |child| normalize(tree, child) })})
  end
end

def normalize_type_path(tree : SyntaxTree, node : SyntaxNode) : JSON::Any
  unless node.kind == SyntaxNodeKind::Path
    raise ProjectionUnsupported.new("type name is not a Path")
  end
  segments = resolved_children(tree, node)
  unless !segments.empty? && segments.all? { |segment| segment.kind == SyntaxNodeKind::PathSegment && segment.name && resolved_children(tree, segment).empty? }
    raise ProjectionUnsupported.new("Path has unsupported segment shape")
  end
  jnode("type_path", {
    "absolute" => jbool(node.path_is_absolute),
    "segments" => jarr(segments.map { |segment| jstr(segment.name.not_nil!) }),
  })
end

def normalize_method_definition(tree : SyntaxTree, node : SyntaxNode, visibility : String? = nil) : JSON::Any
  children = resolved_children(tree, node)
  unless node.kind == SyntaxNodeKind::MethodDef && node.name && node.visibility.nil? && children.size == 2 &&
         children[0].kind == SyntaxNodeKind::MethodSignature && children[1].kind == SyntaxNodeKind::MethodBody
    raise ProjectionUnsupported.new("MethodDef is outside the receiver-free simple-signature subset")
  end
  signature_children = resolved_children(tree, children[0])
  return_type = JSON::Any.new(nil)
  if signature_children.last?.try(&.kind.path?)
    return_type = normalize_type_path(tree, signature_children.pop)
  end
  parameters = signature_children.map { |parameter| normalize_method_parameter(tree, parameter) }
  fields = {
    "name"      => jstr(node.name.not_nil!),
    "signature" => jnode("method_signature", {
      "parameters"  => jarr(parameters),
      "return_type" => return_type,
    }),
    "body" => jnode("method_body", {
      "value" => normalize_body(tree, resolved_children(tree, children[1])),
    }),
  }
  fields["visibility"] = jstr(visibility.not_nil!) if visibility
  jnode("method_def", fields)
end

def normalize_visibility_modifier(tree : SyntaxTree, node : SyntaxNode) : JSON::Any
  children = resolved_children(tree, node)
  unless node.kind == SyntaxNodeKind::VisibilityModifier && children.size == 1 && node.name.nil? && node.value.nil?
    raise ProjectionUnsupported.new("VisibilityModifier is outside the one-method wrapper subset")
  end
  visibility = case node.visibility
               when DeclarationVisibility::Private   then "private"
               when DeclarationVisibility::Protected then "protected"
               else                                       raise ProjectionUnsupported.new("VisibilityModifier lacks private/protected metadata")
               end
  normalize_method_definition(tree, children.first, visibility)
end

def normalize_op_assignment_target(tree : SyntaxTree, node : SyntaxNode) : JSON::Any
  children = resolved_children(tree, node)
  case node.kind
  when SyntaxNodeKind::Var
    raise ProjectionUnsupported.new("OpAssign Var target has children") unless children.empty?
    normalize(tree, node)
  when SyntaxNodeKind::InstanceVariable
    normalize(tree, node)
  when SyntaxNodeKind::ClassVariable
    name = node.name || raise ProjectionUnsupported.new("OpAssign ClassVariable has no name")
    unless children.empty? && node.value.nil? && simple_class_variable_name?(name) && source_text(tree.revision, node) == name
      raise ProjectionUnsupported.new("OpAssign ClassVariable is outside the exact source-owned simple-name subset")
    end
    jnode("class_var", {"name" => jstr(name)})
  when SyntaxNodeKind::Call
    normalized = normalize_selected_call(tree, node)
    unless normalized["form"].as_s == "index_read"
      raise ProjectionUnsupported.new("OpAssign Call target is not an ordinary index read")
    end
    normalized
  else
    raise ProjectionUnsupported.new("OpAssign target is outside the Var, InstanceVariable, ClassVariable, or index-read subset")
  end
end

def normalize_method_member(tree : SyntaxTree, node : SyntaxNode) : JSON::Any
  case node.kind
  when SyntaxNodeKind::MethodDef
    normalize_method_definition(tree, node)
  when SyntaxNodeKind::VisibilityModifier
    normalize_visibility_modifier(tree, node)
  else
    raise ProjectionUnsupported.new("nominal member is outside the simple method subset")
  end
end

def normalize_method_parameter(tree : SyntaxTree, node : SyntaxNode) : JSON::Any
  children = resolved_children(tree, node)
  name = node.name || raise ProjectionUnsupported.new("MethodParameter has no name")
  unless node.kind == SyntaxNodeKind::MethodParameter && simple_definition_parameter_name?(name) &&
         node.value.nil? && node.call_form.nil? && node.visibility.nil? && children.size <= 1 &&
         (children.empty? || children.first.kind == SyntaxNodeKind::Path)
    raise ProjectionUnsupported.new("MethodParameter is outside the simple-name optional-Path subset")
  end
  jnode("parameter", {
    "name" => jstr(name),
    "type" => children.empty? ? JSON::Any.new(nil) : normalize_type_path(tree, children.first),
  })
end

def normalize_class_definition(tree : SyntaxTree, node : SyntaxNode) : JSON::Any
  children = resolved_children(tree, node)
  unless node.kind == SyntaxNodeKind::ClassDef && !node.is_struct && !node.is_abstract && children.size == 2 &&
         children[0].kind == SyntaxNodeKind::Path && children[1].kind == SyntaxNodeKind::NominalBody
    raise ProjectionUnsupported.new("ClassDef is outside the plain class-body subset")
  end
  members = resolved_children(tree, children[1])
  unless !members.empty? && members.all? { |member| member.kind.in?(SyntaxNodeKind::MethodDef, SyntaxNodeKind::VisibilityModifier) }
    raise ProjectionUnsupported.new("NominalBody contains a non-method or empty member list")
  end
  jnode("class_def", {
    "name" => normalize_type_path(tree, children[0]),
    "body" => jnode("class_body", {
      "members" => jarr(members.map { |member| normalize_method_member(tree, member) }),
    }),
  })
end

def normalize_function_definition(tree : SyntaxTree, node : SyntaxNode) : JSON::Any
  children = resolved_children(tree, node)
  unless node.kind == SyntaxNodeKind::FunctionDef && node.name && children.size == 2 &&
         children[0].kind == SyntaxNodeKind::FunctionSignature && children[1].kind == SyntaxNodeKind::FunctionBody
    raise ProjectionUnsupported.new("FunctionDef is outside the typed top-level simple-parameter subset")
  end
  signature_children = resolved_children(tree, children[0])
  unless !signature_children.empty? && signature_children.last.kind == SyntaxNodeKind::Path &&
         signature_children[0...-1].all? { |parameter| parameter.kind == SyntaxNodeKind::Parameter }
    raise ProjectionUnsupported.new("FunctionSignature is outside the typed simple-parameter subset")
  end
  return_type = normalize_type_path(tree, signature_children.last)
  parameters = signature_children[0...-1].map do |parameter|
    parameter_children = resolved_children(tree, parameter)
    name = parameter.name || raise ProjectionUnsupported.new("Parameter has no name")
    unless simple_definition_parameter_name?(name) && parameter.value.nil? && parameter.call_form.nil? &&
           parameter_children.size == 1 && parameter_children.first.kind == SyntaxNodeKind::Path
      raise ProjectionUnsupported.new("Parameter is outside the simple-name Path-type subset")
    end
    jnode("parameter", {
      "name" => jstr(name),
      "type" => normalize_type_path(tree, parameter_children.first),
    })
  end
  jnode("function_def", {
    "name"      => jstr(node.name.not_nil!),
    "signature" => jnode("function_signature", {
      "parameters"  => jarr(parameters),
      "return_type" => return_type,
    }),
    "body" => jnode("function_body", {
      "value" => normalize_body(tree, resolved_children(tree, children[1])),
    }),
  })
end

def normalize_prefix_loop(tree : SyntaxTree, node : SyntaxNode, polarity : String) : JSON::Any
  children = resolved_children(tree, node)
  expected_kind = polarity == "while" ? SyntaxNodeKind::While : SyntaxNodeKind::Until
  unless node.kind == expected_kind && children.size == 2 && node.name.nil? && node.value.nil? &&
         node.call_form.nil? && node.name_span.nil? && node.end_span.nil? && node.header_span.nil? &&
         node.integer_literal.nil? && node.visibility.nil? && !node.path_is_absolute &&
         !node.is_struct && !node.is_abstract && node.block_parameters.empty?
    raise ProjectionUnsupported.new("prefix loop is outside the two-child source shape without metadata")
  end
  jnode("prefix_loop", {
    "polarity"  => jstr(polarity),
    "condition" => normalize(tree, children[0]),
    "body"      => normalize(tree, children[1]),
  })
end

def normalize_control_transfer(tree : SyntaxTree, node : SyntaxNode, expected_kind : SyntaxNodeKind, kind : String) : JSON::Any
  children = resolved_children(tree, node)
  unless node.kind == expected_kind && (children.empty? || children.size == 1) &&
         node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
         !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
         node.end_span.nil? && node.integer_literal.nil? && node.block_parameters.empty? && node.header_span.nil?
    raise ProjectionUnsupported.new("#{kind.capitalize} is outside the optional single-value source shape")
  end
  value = children.empty? ? JSON::Any.new(nil) : normalize(tree, children.first)
  jnode("control_transfer", {"kind" => jstr(kind), "value" => value})
end

def normalize_rescue_arm(tree : SyntaxTree, node : SyntaxNode) : JSON::Any
  children = resolved_children(tree, node)
  unless node.kind == SyntaxNodeKind::RescueArm && node.name_span.nil? == node.name.nil? && (children.size == 1 || children.size == 2)
    raise ProjectionUnsupported.new("RescueArm binder or child shape is invalid")
  end

  types : JSON::Any = JSON::Any.new(nil)
  body = children.last
  if children.size == 2
    type_list = children.first
    unless type_list.kind == SyntaxNodeKind::RescueTypeList
      raise ProjectionUnsupported.new("RescueArm first child is not a RescueTypeList")
    end
    type_nodes = resolved_children(tree, type_list)
    unless !type_nodes.empty? && type_nodes.all? { |type_node| type_node.kind == SyntaxNodeKind::Path }
      raise ProjectionUnsupported.new("RescueTypeList is empty or contains a non-Path")
    end
    types = jarr(type_nodes.map { |type_node| normalize_type_path(tree, type_node) })
  end

  jnode("rescue_arm", {
    "types"  => types,
    "binder" => node.name ? jstr(node.name.not_nil!) : JSON::Any.new(nil),
    "body"   => normalize(tree, body),
  })
end

def normalize_exception_clause(tree : SyntaxTree, node : SyntaxNode, kind : SyntaxNodeKind, tag : String) : JSON::Any
  children = resolved_children(tree, node)
  unless node.kind == kind && node.header_span && children.size == 1
    raise ProjectionUnsupported.new("#{tag} clause has invalid header or body shape")
  end
  jnode(tag, {"body" => normalize(tree, children.first)})
end

def normalize_exception_handler(tree : SyntaxTree, node : SyntaxNode) : JSON::Any
  children = resolved_children(tree, node)
  unless node.kind == SyntaxNodeKind::ExceptionHandler && children.size >= 2
    raise ProjectionUnsupported.new("ExceptionHandler has no protected body or clauses")
  end

  explicit = !node.header_span.nil? && !node.end_span.nil?
  implicit = node.header_span.nil? && node.end_span.nil?
  unless explicit || implicit
    raise ProjectionUnsupported.new("ExceptionHandler has mixed explicit/implicit delimiter metadata")
  end

  index = 1
  rescues = [] of JSON::Any
  while index < children.size && children[index].kind == SyntaxNodeKind::RescueArm
    rescues << normalize_rescue_arm(tree, children[index])
    index += 1
  end

  else_arm : JSON::Any = JSON::Any.new(nil)
  ensure_arm : JSON::Any = JSON::Any.new(nil)
  has_ensure = false
  if index < children.size && children[index].kind == SyntaxNodeKind::ExceptionElseArm
    else_arm = normalize_exception_clause(tree, children[index], SyntaxNodeKind::ExceptionElseArm, "exception_else")
    index += 1
  end
  if index < children.size && children[index].kind == SyntaxNodeKind::ExceptionEnsureArm
    ensure_arm = normalize_exception_clause(tree, children[index], SyntaxNodeKind::ExceptionEnsureArm, "exception_ensure")
    has_ensure = true
    index += 1
  end
  unless index == children.size && (!rescues.empty? || has_ensure)
    raise ProjectionUnsupported.new("ExceptionHandler clause order or required clauses are invalid")
  end

  jnode("exception_handler", {
    "form"      => jstr(explicit ? "explicit" : "implicit"),
    "protected" => normalize(tree, children.first),
    "rescues"   => jarr(rescues),
    "else"      => else_arm,
    "ensure"    => ensure_arm,
  })
end

def simple_block_parameter_name?(name : String) : Bool
  return false if name.empty? || name == "_" || Lexer::KEYWORDS.includes?(name) || name.ends_with?('?') || name.ends_with?('!')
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

def normalize_selected_call(
  tree : SyntaxTree,
  node : SyntaxNode,
  block_value : JSON::Any = JSON::Any.new(nil),
  allow_implicit_arguments : Bool = false,
  has_block : Bool = false,
) : JSON::Any
  children = resolved_children(tree, node)
  name = node.name || raise ProjectionUnsupported.new("Call has no name")
  form = node.call_form || raise ProjectionUnsupported.new("Call has no form")

  unless node.kind == SyntaxNodeKind::Call && node.value.nil? && node.integer_literal.nil? &&
         node.name_span && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
         node.visibility.nil? && node.end_span.nil? && node.header_span.nil? && node.block_parameters.empty?
    raise ProjectionUnsupported.new("Call has unsupported metadata")
  end

  case form
  when CallForm::Implicit
    raise ProjectionUnsupported.new("implicit Call has index name or arguments") unless !index_call_name?(name) && children.empty?
    jnode("call", {
      "form"     => jstr("implicit"),
      "name"     => jstr(name),
      "receiver" => JSON::Any.new(nil),
      "args"     => jarr([] of JSON::Any),
      "block"    => block_value,
    })
  when CallForm::ParenthesizedDirect
    raise ProjectionUnsupported.new("direct Call cannot use an index name") if index_call_name?(name)
    jnode("call", {
      "form"     => jstr("parenthesized_direct"),
      "name"     => jstr(name),
      "receiver" => JSON::Any.new(nil),
      "args"     => jarr(children.map { |child| normalize(tree, child) }),
      "block"    => block_value,
    })
  when CallForm::ImplicitArguments
    route_allowed = (allow_implicit_arguments && has_block) || (!allow_implicit_arguments && !has_block)
    unless route_allowed && !index_call_name?(name) && !children.empty? &&
           children.none? { |child| child.kind.named_argument? }
      raise ProjectionUnsupported.new("implicit-argument Call is outside the no-block or do-block positional subset")
    end
    jnode("call", {
      "form"     => jstr("implicit_arguments"),
      "name"     => jstr(name),
      "receiver" => JSON::Any.new(nil),
      "args"     => jarr(children.map { |child| normalize(tree, child) }),
      "block"    => block_value,
    })
  when CallForm::Receiver, CallForm::ReceiverParenthesized, CallForm::ReceiverCommandArguments
    receiver_and_arguments = node.receiver_argument_children ||
                             raise ProjectionUnsupported.new("receiver Call has no structural receiver/argument roles")
    receiver_ref, argument_refs = receiver_and_arguments
    valid_arity = case form
                  when CallForm::Receiver
                    argument_refs.empty?
                  when CallForm::ReceiverParenthesized
                    true
                  else
                    !argument_refs.empty?
                  end
    unless !index_call_name?(name) && !receiver_ref.nil? && valid_arity
      raise ProjectionUnsupported.new("receiver Call form has unsupported name, receiver, or argument arity")
    end
    jnode("call", {
      "form" => jstr(case form
      when CallForm::Receiver
        "receiver"
      when CallForm::ReceiverParenthesized
        "receiver_parenthesized"
      else
        "receiver_command_arguments"
      end),
      "name"     => jstr(name),
      "receiver" => normalize(tree, tree.resolve(receiver_ref.not_nil!)),
      "args"     => jarr(argument_refs.map { |ref| normalize(tree, tree.resolve(ref)) }),
      "block"    => block_value,
    })
  when CallForm::IndexRead
    unless name == "[]" && !children.empty? && !has_block
      raise ProjectionUnsupported.new("index read is outside the ordered zero-or-more argument subset")
    end
    jnode("call", {
      "form"     => jstr("index_read"),
      "name"     => jstr(name),
      "receiver" => normalize(tree, children[0]),
      "args"     => jarr(children[1..].map { |child| normalize(tree, child) }),
      "block"    => block_value,
    })
  when CallForm::IndexReadSafe
    unless name == "[]?" && !children.empty? && !has_block
      raise ProjectionUnsupported.new("safe index read is outside the ordered zero-or-more argument subset")
    end
    jnode("call", {
      "form"     => jstr("index_read_safe"),
      "name"     => jstr(name),
      "receiver" => normalize(tree, children[0]),
      "args"     => jarr(children[1..].map { |child| normalize(tree, child) }),
      "block"    => block_value,
    })
  else
    raise ProjectionUnsupported.new("Call form is outside the selected closed subset")
  end
end

def index_call_name?(name : String) : Bool
  name == "[]" || name == "[]?"
end

def normalize_call_with_block(tree : SyntaxTree, wrapper : SyntaxNode, children : Array(SyntaxNode)) : JSON::Any
  unless wrapper.kind == SyntaxNodeKind::CallWithBlock && children.size == 2 &&
         wrapper.name.nil? && wrapper.value.nil? && wrapper.integer_literal.nil? &&
         wrapper.call_form.nil? && wrapper.name_span.nil? && !wrapper.path_is_absolute &&
         !wrapper.is_struct && !wrapper.is_abstract && wrapper.visibility.nil? &&
         wrapper.end_span.nil? && wrapper.header_span.nil? && wrapper.block_parameters.empty?
    raise ProjectionUnsupported.new("CallWithBlock is outside the exact Call/Block wrapper shape")
  end

  call = children[0]
  block = children[1]
  unless call.kind == SyntaxNodeKind::Call && block.kind == SyntaxNodeKind::Block &&
         wrapper.span.start_byte == call.span.start_byte && wrapper.span.end_byte == block.span.end_byte &&
         call.span.end_byte <= block.span.start_byte && block.end_span
    raise ProjectionUnsupported.new("CallWithBlock has detached or malformed Call/Block children")
  end

  unless block.name.nil? && block.value.nil? && block.integer_literal.nil? && block.call_form.nil? &&
         block.name_span.nil? && !block.path_is_absolute && !block.is_struct && !block.is_abstract &&
         block.visibility.nil?
    raise ProjectionUnsupported.new("Block has unsupported metadata")
  end

  block_source = source_text(tree.revision, block)
  brace_block = block_source.starts_with?("{")
  do_block = block_source.starts_with?("do")
  unless brace_block || do_block
    raise ProjectionUnsupported.new("Block delimiter is outside the brace/do subset")
  end

  parameters = block.block_parameters.map(&.name)
  unless parameters.uniq.size == parameters.size && parameters.all? { |name| simple_block_parameter_name?(name) }
    raise ProjectionUnsupported.new("Block parameters are not a distinct simple-name list")
  end
  unless parameters.empty? == block.header_span.nil?
    raise ProjectionUnsupported.new("Block parameter header metadata is inconsistent")
  end

  form = call.call_form
  if brace_block
    unless form.try(&.in?(CallForm::Implicit, CallForm::ParenthesizedDirect, CallForm::Receiver,
             CallForm::ReceiverParenthesized, CallForm::ReceiverCommandArguments))
      raise ProjectionUnsupported.new("brace block call form is outside the admitted route")
    end
  else
    unless form.try(&.in?(CallForm::Implicit, CallForm::ImplicitArguments, CallForm::ParenthesizedDirect,
             CallForm::Receiver, CallForm::ReceiverParenthesized, CallForm::ReceiverCommandArguments))
      raise ProjectionUnsupported.new("do block call form is outside the admitted route")
    end
  end

  block_payload = jnode("block", {
    "parameters" => jarr(parameters.map { |name| jstr(name) }),
    "body"       => normalize_body(tree, resolved_children(tree, block)),
  })
  normalize_selected_call(tree, call, block_payload, do_block, true)
end

def normalize_root(tree : SyntaxTree) : JSON::Any
  root = tree.resolve(tree.root)
  normalized = normalize(tree, root)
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

def normalize_interpolated_pieces(tree : SyntaxTree, nodes : Array(SyntaxNode)) : JSON::Any
  pieces = [] of JSON::Any
  nodes.each do |piece|
    case piece.kind
    when SyntaxNodeKind::StringInterpolationText
      raise ProjectionUnsupported.new("string text piece has children or no value") unless resolved_children(tree, piece).empty? && piece.value
      append_interpolation_piece(pieces, jnode("string", {"value" => jstr(piece.value.not_nil!)}))
    when SyntaxNodeKind::StringInterpolationExpression
      children = resolved_children(tree, piece)
      raise ProjectionUnsupported.new("string interpolation expression has unexpected arity") unless children.size == 1
      append_interpolation_piece(pieces, normalize(tree, children.first))
    else
      raise ProjectionUnsupported.new("interpolated string has a non-piece child")
    end
  end
  if pieces.all? { |part| part["tag"].as_s == "string" }
    return jnode("string", {"value" => jstr(pieces.map { |part| part["value"].as_s }.join)})
  end
  jnode("interpolated", {"pieces" => jarr(pieces)})
end

def normalize(tree : SyntaxTree, node : SyntaxNode) : JSON::Any
  children = resolved_children(tree, node)
  case node.kind
  when SyntaxNodeKind::Nop
    jnode("nop")
  when SyntaxNodeKind::NumberLiteral
    payload = node.integer_literal || raise ProjectionUnsupported.new("NumberLiteral has no authenticated integer payload")
    raw = source_text(tree.revision, node)
    unless payload.kind == IntegerLiteralKind::Decimal && payload.raw_spelling == raw && canonical_i32_decimal?(raw) && payload.value == raw.to_i64
      raise ProjectionUnsupported.new("number is outside the authenticated unsuffixed decimal i32 subset")
    end
    jnode("number", {"text" => jstr(raw), "kind" => jstr("i32")})
  when SyntaxNodeKind::BoolLiteral
    token = source_text(tree.revision, node)
    unless token == "true" || token == "false"
      raise ProjectionUnsupported.new("BoolLiteral source token is not true/false")
    end
    jnode("bool", {"value" => jbool(token == "true")})
  when SyntaxNodeKind::Var
    name = node.name || raise ProjectionUnsupported.new("Var has no name")
    jnode("var", {"name" => jstr(name)})
  when SyntaxNodeKind::InstanceVariable
    name = node.name || raise ProjectionUnsupported.new("InstanceVariable has no name")
    unless children.empty? && node.value.nil? && simple_instance_variable_name?(name) && source_text(tree.revision, node) == name
      raise ProjectionUnsupported.new("InstanceVariable is outside the exact source-owned simple-name subset")
    end
    jnode("instance_var", {"name" => jstr(name)})
  when SyntaxNodeKind::StringLiteral
    raise ProjectionUnsupported.new("StringLiteral has children or no decoded value") unless children.empty? && node.value
    jnode("string", {"value" => jstr(node.value.not_nil!)})
  when SyntaxNodeKind::InterpolatedString
    normalize_interpolated_pieces(tree, children)
  when SyntaxNodeKind::ClassDef
    normalize_class_definition(tree, node)
  when SyntaxNodeKind::FunctionDef
    normalize_function_definition(tree, node)
  when SyntaxNodeKind::MethodDef
    normalize_method_definition(tree, node)
  when SyntaxNodeKind::VisibilityModifier
    normalize_visibility_modifier(tree, node)
  when SyntaxNodeKind::While
    normalize_prefix_loop(tree, node, "while")
  when SyntaxNodeKind::Until
    normalize_prefix_loop(tree, node, "until")
  when SyntaxNodeKind::Return
    normalize_control_transfer(tree, node, SyntaxNodeKind::Return, "return")
  when SyntaxNodeKind::Break
    normalize_control_transfer(tree, node, SyntaxNodeKind::Break, "break")
  when SyntaxNodeKind::Next
    normalize_control_transfer(tree, node, SyntaxNodeKind::Next, "next")
  when SyntaxNodeKind::PointerOf
    unless children.size == 1 && node.name.nil? && node.value.nil? && node.call_form.nil? &&
           node.name_span.nil? && node.end_span.nil? && node.header_span.nil? &&
           node.integer_literal.nil? && node.visibility.nil? && !node.path_is_absolute &&
           !node.is_struct && !node.is_abstract && node.block_parameters.empty?
      raise ProjectionUnsupported.new("PointerOf is outside the one-child source shape without metadata")
    end
    jnode("pointer_of", {"expression" => normalize(tree, children.first)})
  when SyntaxNodeKind::CallWithBlock
    normalize_call_with_block(tree, node, children)
  when SyntaxNodeKind::ExceptionHandler
    normalize_exception_handler(tree, node)
  when SyntaxNodeKind::Assign
    raise ProjectionUnsupported.new("Assign has unexpected arity") unless children.size == 2
    jnode("assign", {
      "target" => normalize(tree, children[0]),
      "value"  => normalize(tree, children[1]),
    })
  when SyntaxNodeKind::OpAssign
    op = node.name || raise ProjectionUnsupported.new("OpAssign has no operator stem")
    operator_span = node.name_span || raise ProjectionUnsupported.new("OpAssign has no source-owned operator span")
    operator_start = operator_span.start_byte.to_i
    operator_end = operator_span.end_byte.to_i
    operator_text = String.new(tree.revision.bytes[operator_start...operator_end])
    unless children.size == 2 && (op == "+" || op == "-" || op == "*") &&
           node.value.nil? && node.call_form.nil? && node.visibility.nil? && node.end_span.nil? &&
           node.header_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
           node.block_parameters.empty? && node.span.start_byte == children[0].span.start_byte &&
           node.span.end_byte == children[1].span.end_byte && operator_start >= node.span.start_byte.to_i &&
           operator_end <= node.span.end_byte.to_i && operator_text == op + "=" &&
           operator_span.start_byte >= children[0].span.end_byte && operator_span.end_byte <= children[1].span.start_byte
      raise ProjectionUnsupported.new("OpAssign is outside the exact source-owned two-child operator shape")
    end
    jnode("op_assign", {
      "target" => normalize_op_assignment_target(tree, children[0]),
      "op"     => jstr(op),
      "value"  => normalize(tree, children[1]),
    })
  when SyntaxNodeKind::MultiAssign
    layout = node.multi_assignment_layout || raise ProjectionUnsupported.new("MultiAssign lacks source-owned target layout")
    target_count = layout.target_count
    assignment_span = layout.assignment_span
    assignment_start = assignment_span.start_byte.to_i
    assignment_end = assignment_span.end_byte.to_i
    unless target_count >= 2 && assignment_end == assignment_start + 1 &&
           assignment_start >= node.span.start_byte.to_i && assignment_end <= node.span.end_byte.to_i &&
           String.new(tree.revision.bytes[assignment_start...assignment_end]) == "="
      raise ProjectionUnsupported.new("MultiAssign assignment operator span is not an exact source-owned '=' token")
    end
    value_count = children.size - target_count
    unless value_count == 1 || value_count == target_count
      raise ProjectionUnsupported.new("MultiAssign has an unsupported target/value arity")
    end
    targets = children[0...target_count]
    values = children[target_count..]
    unless targets.size == target_count && targets.all? do |target|
             target.kind == SyntaxNodeKind::Var || target.kind == SyntaxNodeKind::InstanceVariable
           end
      raise ProjectionUnsupported.new("MultiAssign is outside the Var/InstanceVariable target subset")
    end
    jnode("multi_assign", {
      "targets" => jarr(targets.map { |target| normalize(tree, target) }),
      "values"  => jarr(values.map { |value| normalize(tree, value) }),
    })
  when SyntaxNodeKind::RangeLiteral
    operator = node.value || raise ProjectionUnsupported.new("RangeLiteral has no source-owned operator")
    unless (operator == ".." || operator == "...") && children.size == 2
      raise ProjectionUnsupported.new("RangeLiteral is outside the exact two-endpoint operator subset")
    end
    jnode("range_literal", {
      "exclusive" => jbool(operator == "..."),
      "left"      => normalize(tree, children[0]),
      "right"     => normalize(tree, children[1]),
    })
  when SyntaxNodeKind::ArrayLiteral
    unless node.name.nil? && node.value.nil? && children.size == 1
      raise ProjectionUnsupported.new("ArrayLiteral is outside the exact typed-empty subset")
    end
    jnode("array_literal", {
      "elements"     => jarr([] of JSON::Any),
      "element_type" => normalize_type_path(tree, children.first),
    })
  when SyntaxNodeKind::NonemptyArrayLiteral
    unless node.name.nil? && node.value.nil? && !children.empty?
      raise ProjectionUnsupported.new("NonemptyArrayLiteral is outside the exact untyped subset")
    end
    jnode("array_literal", {
      "elements"     => jarr(children.map { |element| normalize(tree, element) }),
      "element_type" => JSON::Any.new(nil),
    })
  when SyntaxNodeKind::And
    raise ProjectionUnsupported.new("And has unexpected arity") unless children.size == 2
    jnode("and", {"left" => normalize(tree, children[0]), "right" => normalize(tree, children[1])})
  when SyntaxNodeKind::Or
    raise ProjectionUnsupported.new("Or has unexpected arity") unless children.size == 2
    jnode("or", {"left" => normalize(tree, children[0]), "right" => normalize(tree, children[1])})
  when SyntaxNodeKind::Expressions
    jnode("seq", {"items" => jarr(children.map { |child| normalize(tree, child) })})
  when SyntaxNodeKind::ExpressionsParen
    raise ProjectionUnsupported.new("parenthesized expression has unexpected arity") unless children.size == 1
    jnode("group", {"value" => normalize(tree, children.first)})
  when SyntaxNodeKind::Call
    normalize_selected_call(tree, node)
  when SyntaxNodeKind::If
    raise ProjectionUnsupported.new("If has unexpected arity") unless children.size == 3
    jnode("if", {
      "condition" => normalize(tree, children[0]),
      "then"      => normalize(tree, children[1]),
      "else"      => normalize(tree, children[2]),
      "ternary"   => jbool(false),
    })
  when SyntaxNodeKind::Ternary
    raise ProjectionUnsupported.new("Ternary has unexpected arity") unless children.size == 3
    jnode("if", {
      "condition" => normalize(tree, children[0]),
      "then"      => normalize(tree, children[1]),
      "else"      => normalize(tree, children[2]),
      "ternary"   => jbool(true),
    })
  when SyntaxNodeKind::Unless
    raise ProjectionUnsupported.new("Unless has unexpected arity") unless children.size == 3
    jnode("unless", {
      "condition" => normalize(tree, children[0]),
      "then"      => normalize(tree, children[1]),
      "else"      => normalize(tree, children[2]),
    })
  when SyntaxNodeKind::Case
    raise ProjectionUnsupported.new("subjectless or empty Case is outside this subset") if children.size < 2
    subject = children[0]
    arms = [] of JSON::Any
    else_value = jnode("nop")
    saw_else = false
    children[1..].each_with_index do |arm, position|
      case arm.kind
      when SyntaxNodeKind::WhenArm
        raise ProjectionUnsupported.new("When follows ElseArm") if saw_else
        parts = resolved_children(tree, arm)
        raise ProjectionUnsupported.new("WhenArm shape is outside this subset") unless parts.size == 2 && parts[0].kind == SyntaxNodeKind::WhenHeader && parts[1].kind == SyntaxNodeKind::WhenBody
        conditions = resolved_children(tree, parts[0])
        raise ProjectionUnsupported.new("empty When condition list") if conditions.empty?
        arms << jnode("when", {
          "conditions" => jarr(conditions.map { |condition| normalize(tree, condition) }),
          "body"       => normalize_body(tree, resolved_children(tree, parts[1])),
        })
      when SyntaxNodeKind::ElseArm
        raise ProjectionUnsupported.new("duplicate or nonfinal ElseArm") if saw_else || position != children.size - 2
        saw_else = true
        else_value = normalize_body(tree, resolved_children(tree, arm))
      else
        raise ProjectionUnsupported.new("Case has a non-arm child")
      end
    end
    jnode("case", {"subject" => normalize(tree, subject), "whens" => jarr(arms), "else" => else_value})
  else
    raise ProjectionUnsupported.new("unmapped candidate syntax node: #{node.kind}")
  end
end

def range_json(range : SourceSpan | RawByteRange) : JSON::Any
  jnode("range", {"start_byte" => jint(range.start_byte), "end_byte" => jint(range.end_byte)})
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

abort "usage: candidate_normalized_ast_probe MANIFEST FIXTURE_ROOT" unless ARGV.size == 2
manifest = JSON.parse(File.read(ARGV[0]))
raise "unexpected manifest schema" unless manifest["schema"].as_s == MANIFEST_SCHEMA
rows = manifest["fixtures"].as_a
raise "manifest fixture roster must be nonempty" if rows.empty?
rows.each do |row|
  id, source = authenticated_source(row, ARGV[1])
  digest = Digest::SHA256.hexdigest(source)
  uri = "mem://common-control-ast-diff/#{id}"
  revision = SourceRevision.capture(SourceUnitKey.new("common-control-ast-diff", uri, "root"), source.to_slice)
  result = Parser.new(revision).parse
  status = result.status.to_s.downcase
  if result.status.complete?
    begin
      tree = result.tree.not_nil!
      normalized = normalize_root(tree)
      puts jrecord({"fixture" => jstr(id), "parser_status" => jstr(status), "source_sha256" => jstr(digest), "projection_status" => jstr("mapped"), "normalized" => normalized}).to_json
    rescue error : ProjectionUnsupported
      puts jrecord({"fixture" => jstr(id), "parser_status" => jstr(status), "source_sha256" => jstr(digest), "projection_status" => jstr("incomparable"), "projection_error" => jstr(error.reason)}).to_json
    end
  else
    issue = result.issue.not_nil!
    puts jrecord({
      "fixture"       => jstr(id),
      "parser_status" => jstr(status),
      "source_sha256" => jstr(digest),
      "issue"         => jnode("issue", {
        "code"    => jstr(issue.code.to_s),
        "message" => jstr(issue.message),
        "range"   => range_json(issue.range),
      }),
    }).to_json
  end
end
