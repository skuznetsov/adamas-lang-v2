require "json"
require "../../src/adamas_v2"

private module ParserSliceProjectionOptions
  @@nominal_type_schema = "legacy-v1"

  def self.nominal_type_schema : String
    @@nominal_type_schema
  end

  def self.nominal_type_schema=(value : String) : String
    @@nominal_type_schema = value
  end
end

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

private def emit_type_name(
  json : JSON::Builder,
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  allow_self : Bool = false,
  allow_generic : Bool = false,
  allow_function_union : Bool = false,
) : Nil
  node = tree.resolve(ref)
  case node.kind
  when .path?
    segments = node.children.map { |child| tree.resolve(child) }
    raise "candidate type Path must contain only PathSegments" unless !segments.empty? && segments.all?(&.kind.path_segment?)
    if !node.path_is_absolute && segments.size == 1
      json.object do
        json.field "kind", "TypeName"
        json.field "value", segments.first.name.not_nil!
      end
    else
      json.object do
        json.field "kind", "Path"
        json.field "absolute", node.path_is_absolute
        json.field "segments" do
          json.array do
            segments.each do |segment|
              json.object do
                json.field "kind", "PathSegment"
                json.field "name", segment.name.not_nil!
              end
            end
          end
        end
      end
    end
  when .nilable_type?
    raise "candidate NilableType must have exactly one Path/NilableType child" unless node.children.size == 1
    child = tree.resolve(node.children.first)
    child_allowed = child.kind.path? || child.kind.nilable_type? || (allow_generic && child.kind.generic_type?)
    raise "candidate NilableType child must be Path/NilableType or an admitted GenericType" unless child_allowed
    json.object do
      json.field "kind", "NilableType"
      json.field "child" do
        emit_type_name(json, tree, child.ref, allow_self: allow_self, allow_generic: allow_generic)
      end
    end
  when .generic_type?
    unless allow_generic && ParserSliceProjectionOptions.nominal_type_schema.in?("generic-types-v1", "generic-types-v2")
      raise "candidate GenericType is outside the selected nominal type schema"
    end
    children = node.children
    unless children.size >= 2 && node.name.nil? && node.value.nil? && node.call_form.nil? &&
           node.name_span.nil? && node.end_span.nil? && node.integer_literal.nil? && node.visibility.nil? &&
           !node.path_is_absolute && !node.is_struct && !node.is_abstract
      raise "candidate GenericType must be payload-free with a Path base and at least one ordered argument"
    end
    base = tree.resolve(children.first)
    raise "candidate GenericType base must be a Path" unless base.kind.path?
    json.object do
      json.field "kind", "GenericType"
      json.field "base" do
        emit_type_name(json, tree, base.ref)
      end
      json.field "arguments" do
        json.array do
          children[1..].each do |argument_ref|
            argument = tree.resolve(argument_ref)
            unless argument.kind.in?(AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::NilableType, AdamasV2::SyntaxNodeKind::GenericType)
              raise "candidate GenericType argument must be a Path, GenericType, or NilableType"
            end
            emit_type_name(json, tree, argument_ref, allow_generic: true)
          end
        end
      end
    end
  when .union_type?
    unless allow_function_union && node.children.size >= 2 &&
           node.children.all? { |child_ref| tree.resolve(child_ref).kind.path? }
      raise "candidate UnionType is outside the root FunctionDef parameter Path union adapter"
    end
    json.object do
      json.field "kind", "UnionType"
      json.field "types" do
        json.array do
          node.children.each { |child_ref| emit_type_name(json, tree, child_ref) }
        end
      end
    end
  when .self_type?
    raise "candidate SelfType is outside its caller-gated nominal slot" unless allow_self && node.value == "self" && node.children.empty?
    json.object { json.field "kind", "SelfType" }
  else
    raise "candidate type root must be Path or NilableType"
  end
end

private def emit_nominal_type_name(json : JSON::Builder, tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef, allow_generic : Bool = false) : Nil
  emit_type_name(json, tree, ref, allow_self: true, allow_generic: allow_generic)
end

private def type_node?(tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef) : Bool
  node = tree.resolve(ref)
  node.kind.path? || node.kind.nilable_type? || node.kind.self_type? || node.kind.generic_type?
end

private def direct_generic_owner_type_declaration?(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : Bool
  return false unless ParserSliceProjectionOptions.nominal_type_schema == "generic-types-v2"
  if node.kind.type_declaration?
    return node.children.size == 2 && tree.resolve(node.children.first).kind.instance_variable?
  end
  return false unless node.kind.call? && node.name == "getter" &&
                      node.call_form.try(&.to_s) == "ImplicitArguments" && node.children.size == 1
  declaration = tree.resolve(node.children.first)
  declaration.kind.type_declaration? && declaration.children.size == 2 &&
    tree.resolve(declaration.children.first).kind.var?
end

private def emit_nominal_children(json : JSON::Builder, tree : AdamasV2::SyntaxTree, refs : Array(AdamasV2::NodeRef), profile : String) : Nil
  json.array do
    refs.each do |child|
      node = tree.resolve(child)
      owner_context = nil
      owner_context = "field" if ParserSliceProjectionOptions.nominal_type_schema == "generic-types-v2" &&
                                 node.kind.type_declaration? && node.children.size == 2 &&
                                 tree.resolve(node.children.first).kind.instance_variable?
      owner_context = "getter-call" if direct_generic_owner_type_declaration?(tree, node) && node.kind.call?
      emit_node(
        json, tree, child, profile,
        allow_generic_method_types: node.kind.method_def?,
        generic_owner_context: owner_context,
      )
    end
  end
end

private def validate_nominal_end_span!(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : Nil
  span = node.end_span || raise "candidate nominal declaration omitted its owned end span"
  unless span.end_byte - span.start_byte == 3 &&
         tree.revision.byte_at(span.start_byte) == 'e'.ord.to_u8 &&
         tree.revision.byte_at(span.start_byte + 1) == 'n'.ord.to_u8 &&
         tree.revision.byte_at(span.start_byte + 2) == 'd'.ord.to_u8 &&
         span.end_byte == node.span.end_byte
    raise "candidate nominal declaration end span does not own its exact closing end token"
  end
end

private def emit_span(json : JSON::Builder, span : AdamasV2::SourceSpan) : Nil
  emit_range(json, span.start_byte, span.end_byte)
end

private def validate_call_with_block!(tree : AdamasV2::SyntaxTree, wrapper : AdamasV2::SyntaxNode, call : AdamasV2::SyntaxNode, block : AdamasV2::SyntaxNode) : Nil
  unless wrapper.kind.call_with_block? && call.kind.call? && block.kind.block? &&
         call.call_form.try(&.receiver?) && call.children.size == 1 &&
         wrapper.children == [call.ref, block.ref]
    raise "candidate CallWithBlock has an unsupported child layout or call form"
  end
  unless call.span.start_byte == wrapper.span.start_byte &&
         call.span.end_byte <= block.span.start_byte &&
         block.span.end_byte == wrapper.span.end_byte
    raise "candidate CallWithBlock spans do not contain the call and block in source order"
  end

  end_span = block.end_span || raise "candidate Block omitted its exact closing end span"
  unless end_span.end_byte - end_span.start_byte == 3 &&
         tree.revision.byte_at(block.span.start_byte) == 'd'.ord.to_u8 &&
         tree.revision.byte_at(block.span.start_byte + 1) == 'o'.ord.to_u8 &&
         tree.revision.byte_at(end_span.start_byte) == 'e'.ord.to_u8 &&
         tree.revision.byte_at(end_span.start_byte + 1) == 'n'.ord.to_u8 &&
         tree.revision.byte_at(end_span.start_byte + 2) == 'd'.ord.to_u8 &&
         block.span.end_byte == end_span.end_byte
    raise "candidate Block spans do not own exact do/end keywords"
  end
end

private def emit_node(
  json : JSON::Builder,
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  profile : String = "core",
  include_call_span : Bool = false,
  allow_generic_method_types : Bool = false,
  generic_owner_context : String? = nil,
  allow_root_function_parameter_union : Bool = false,
) : Nil
  function_profile = profile == "functions"
  source_unit_profile = profile == "source-unit"
  core_profile = profile == "core"
  nominal_profile = profile == "nominal-declarations"
  string_require_profile = source_unit_profile || nominal_profile
  call_form_profile = function_profile || source_unit_profile || nominal_profile
  node = tree.resolve(ref)
  json.object do
    case node.kind
    when .nop?
      json.field "kind", "Nop"
    when .expressions?
      json.field "kind", "Expressions"
      json.field "paren", false
      json.field "children" do
        json.array do
          node.children.each do |child_ref|
            child = tree.resolve(child_ref)
            direct_root_function = allow_root_function_parameter_union && child.kind.function_def?
            emit_node(json, tree, child_ref, profile, allow_root_function_parameter_union: direct_root_function)
          end
        end
      end
    when .expressions_paren?
      json.field "kind", "Expressions"
      json.field "paren", true
      json.field "children" do
        json.array { node.children.each { |child| emit_node(json, tree, child, profile) } }
      end
    when .string_literal?
      raise "candidate StringLiteral is outside the source-unit/nominal profile" unless string_require_profile
      json.field "kind", "StringLiteral"
      json.field "value", node.value.not_nil!
    when .require?
      raise "candidate Require is outside the source-unit/nominal profile" unless string_require_profile
      json.field "kind", "Require"
      json.field "value", node.value.not_nil!
    when .number_literal?
      value = node.value.not_nil!
      json.field "kind", "NumberLiteral"
      json.field "value", value
      literal = node.integer_literal
      if literal && literal.kind.decimal_u_int8?
        json.field "numeric_kind", "u8"
      elsif literal && literal.kind.decimal_u_int64?
        json.field "numeric_kind", "u64"
      elsif literal && literal.kind.decimal? && literal.raw_spelling.ends_with?("_i64")
        json.field "numeric_kind", "i64"
      else
        numeric_value = value.to_i64
        json.field "numeric_kind", numeric_value.in?(Int32::MIN.to_i64..Int32::MAX.to_i64) ? "i32" : "i64"
      end
    when .bool_literal?
      json.field "kind", "BoolLiteral"
      json.field "value", node.value == "true"
    when .nil_literal?
      raise "candidate NilLiteral is outside the nominal expression adapter" unless nominal_profile
      json.field "kind", "NilLiteral"
    when .nil_predicate?
      raise "candidate NilPredicate is outside the nominal expression adapter" unless nominal_profile
      unless node.children.size == 1 && node.name.nil? && node.value.nil? && node.call_form.nil? &&
             node.name_span.nil? && node.end_span.nil? && node.integer_literal.nil? && node.visibility.nil? &&
             !node.path_is_absolute && !node.is_struct && !node.is_abstract
        raise "candidate NilPredicate must be a metadata-free node with exactly one receiver"
      end
      json.field "kind", "NilPredicate"
      json.field "receiver" do
        emit_node(json, tree, node.children.first, profile)
      end
    when .var?
      json.field "kind", "Var"
      json.field "name", node.name.not_nil!
    when .instance_variable?
      raise "candidate InstanceVariable is outside the nominal profile" unless nominal_profile
      json.field "kind", "InstanceVariable"
      json.field "name", node.name.not_nil!
    when .class_variable?
      raise "candidate ClassVariable is outside the nominal profile" unless nominal_profile
      json.field "kind", "ClassVariable"
      json.field "name", node.name.not_nil!
    when .call_with_block?
      raise "candidate CallWithBlock is outside the nominal profile" unless nominal_profile
      children = node.children
      raise "candidate CallWithBlock must contain exactly a Call and Block" unless children.size == 2
      call = tree.resolve(children[0])
      block = tree.resolve(children[1])
      validate_call_with_block!(tree, node, call, block)
      json.field "kind", "CallWithBlock"
      json.field "span" do
        emit_span(json, node.span)
      end
      json.field "children" do
        json.array do
          emit_node(json, tree, call.ref, profile, include_call_span: true)
          emit_node(json, tree, block.ref, profile)
        end
      end
    when .block?
      raise "candidate Block is outside the nominal profile" unless nominal_profile
      unless node.block_parameters.empty? && node.header_span.nil?
        raise "candidate Block parameter/header metadata is outside the legacy projection"
      end
      end_span = node.end_span || raise "candidate Block omitted its exact closing end span"
      json.field "kind", "Block"
      json.field "span" do
        emit_span(json, node.span)
      end
      json.field "end_span" do
        emit_span(json, end_span)
      end
      json.field "children" do
        json.array { node.children.each { |child| emit_node(json, tree, child, profile) } }
      end
    when .call?
      children = node.children
      getter_owner = generic_owner_context == "getter-call"
      if getter_owner
        unless ParserSliceProjectionOptions.nominal_type_schema == "generic-types-v2" && node.name == "getter" &&
               node.call_form.try(&.to_s) == "ImplicitArguments" && children.size == 1
          raise "candidate generic getter must be a direct receiver-free typed getter call"
        end
        declaration = tree.resolve(children.first)
        unless declaration.kind.type_declaration? && declaration.children.size == 2 &&
               tree.resolve(declaration.children.first).kind.var?
          raise "candidate generic getter must own one typed local declaration"
        end
      end
      json.field "kind", "Call"
      json.field "name", node.name.not_nil!
      if include_call_span
        json.field "span" do
          emit_span(json, node.span)
        end
      end
      if call_form_profile
        json.field "form", node.call_form.not_nil!.to_s
      end
      index_read = node.call_form.try(&.in?(AdamasV2::CallForm::IndexRead, AdamasV2::CallForm::IndexReadSafe)) == true
      receiver_call = node.call_form.try(&.receiver?) == true || node.call_form.try(&.receiver_parenthesized?) == true || index_read
      receiver = if call_form_profile
                   children.first if (node.call_form.try(&.operator?) || receiver_call) && !children.empty?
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
            elsif receiver_call
              children.each_with_index do |child, index|
                emit_node(json, tree, child, profile) unless index == 0
              end
            else
              children.each_with_index do |child, index|
                child_owner = nil
                child_owner = "getter-declaration" if getter_owner && index == 0
                emit_node(json, tree, child, profile, generic_owner_context: child_owner)
              end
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
    when .op_assign?
      raise "candidate OpAssign is outside the nominal profile" unless core_profile || nominal_profile
      children = node.children
      unless children.size == 2 && node.name.try(&.in?("+", "-", "*"))
        raise "candidate OpAssign has an unsupported target, operator, or child layout"
      end
      target_kind = tree.resolve(children[0]).kind
      unless (core_profile && target_kind.var?) || (nominal_profile && target_kind.class_variable?)
        raise "candidate OpAssign has an unsupported target, operator, or child layout"
      end
      json.field "kind", "OpAssign"
      json.field "op", node.name.not_nil!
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
    when .and?
      raise "candidate And is outside the nominal profile" unless nominal_profile
      children = node.children
      raise "candidate And requires exactly two operands" unless children.size == 2
      json.field "kind", "And"
      json.field "left" do
        emit_node(json, tree, children[0], profile)
      end
      json.field "right" do
        emit_node(json, tree, children[1], profile)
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
      raise "candidate FunctionDef is outside the functions/nominal profile" unless function_profile || nominal_profile
      signature = tree.resolve(node.children[0])
      signature_children = signature.children
      result_type = signature_children.last
      json.field "kind", "FunctionDef"
      json.field "name", node.name.not_nil!
      json.field "args" do
        json.array do
          signature_children[0...-1].each do |parameter_ref|
            parameter = tree.resolve(parameter_ref)
            raise "candidate FunctionDef parameter default is outside the functions adapter" unless parameter.children.size == 1
            json.object do
              json.field "name", parameter.name.not_nil!
              json.field "restriction" do
                emit_type_name(
                  json, tree, parameter.children.first,
                  allow_function_union: allow_root_function_parameter_union,
                )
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
    when .method_def?
      raise "candidate MethodDef is outside the nominal profile" unless nominal_profile
      signature = tree.resolve(node.children[0])
      signature_children = signature.children
      result_type = if last = signature_children.last?
                      last if type_node?(tree, last)
                    end
      parameter_count = result_type ? signature_children.size - 1 : signature_children.size
      json.field "kind", "FunctionDef"
      json.field "name", node.name.not_nil!
      json.field "args" do
        json.array do
          signature_children[0...parameter_count].each do |parameter_ref|
            parameter = tree.resolve(parameter_ref)
            raise "candidate MethodDef external parameter names are outside this adapter" if parameter.external_parameter_name
            if parameter.kind.instance_variable_parameter?
              unless parameter.children.size.in?(1..2) &&
                     !tree.resolve(parameter.children.first).kind.parameter_default?
                raise "candidate InstanceVariableParameter requires a restriction and optional default"
              end
            elsif !parameter.kind.method_parameter?
              raise "candidate MethodDef parameter has an unsupported kind"
            end
            unless parameter.children.size.in?(0..2)
              raise "candidate MethodDef parameter has an unsupported child layout"
            end
            restriction_ref : AdamasV2::NodeRef? = nil
            default_wrapper : AdamasV2::SyntaxNode? = nil
            case parameter.children.size
            when 1
              only_child = tree.resolve(parameter.children.first)
              if only_child.kind.parameter_default?
                default_wrapper = only_child
              else
                restriction_ref = only_child.ref
              end
            when 2
              restriction_ref = parameter.children[0]
              wrapper = tree.resolve(parameter.children[1])
              unless wrapper.kind.parameter_default? && wrapper.children.size == 1
                raise "candidate MethodDef parameter has an invalid default wrapper"
              end
              default_wrapper = wrapper
            end
            json.object do
              json.field "name", parameter.name.not_nil!
              if wrapper = default_wrapper
                json.field "default_value" do
                  emit_node(json, tree, wrapper.children.first, profile)
                end
              end
              if restriction = restriction_ref
                json.field "restriction" do
                  emit_nominal_type_name(json, tree, restriction, allow_generic: allow_generic_method_types)
                end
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
        if result = result_type
          emit_nominal_type_name(json, tree, result, allow_generic: allow_generic_method_types)
        else
          json.null
        end
      end
    when .type_declaration?
      raise "candidate TypeDeclaration is outside the nominal profile" unless nominal_profile
      children = node.children
      raise "candidate TypeDeclaration has an invalid child layout" unless children.size == 2
      target = tree.resolve(children[0])
      raise "candidate TypeDeclaration has an unsupported target" unless target.kind.var? || target.kind.instance_variable?
      declared_type = tree.resolve(children[1])
      owner_type = ParserSliceProjectionOptions.nominal_type_schema == "generic-types-v2" &&
                   ((generic_owner_context == "field" && target.kind.instance_variable?) ||
                    (generic_owner_context == "getter-declaration" && target.kind.var?))
      unless declared_type.kind.path? || declared_type.kind.nilable_type? || (owner_type && declared_type.kind.generic_type?)
        raise "candidate TypeDeclaration generic type requires a direct stored-field or getter owner"
      end
      json.field "kind", "TypeDeclaration"
      json.field "var" do
        json.object do
          json.field "kind", target.kind.instance_variable? ? "InstanceVariable" : "Var"
          json.field "name", target.name.not_nil!
        end
      end
      json.field "declared_type" { emit_nominal_type_name(json, tree, children.last, allow_generic: owner_type) }
    when .path?
      raise "candidate Path is outside the nominal-declarations profile" unless nominal_profile
      json.field "kind", "Path"
      json.field "absolute", node.path_is_absolute
      json.field "segments" do
        json.array do
          node.children.each do |segment_ref|
            segment = tree.resolve(segment_ref)
            raise "candidate Path contains a non-PathSegment child" unless segment.kind.path_segment?
            json.object do
              json.field "kind", "PathSegment"
              json.field "name", segment.name.not_nil!
            end
          end
        end
      end
    when .path_segment?
      raise "candidate PathSegment is outside the nominal-declarations profile" unless nominal_profile
      json.field "kind", "PathSegment"
      json.field "name", node.name.not_nil!
    when .type_parameter_list?
      raise "candidate TypeParameterList is outside the nominal-declarations profile" unless nominal_profile
      json.field "kind", "TypeParameterList"
      json.field "parameters" do
        json.array do
          node.children.each do |parameter_ref|
            parameter = tree.resolve(parameter_ref)
            raise "candidate TypeParameterList contains a non-TypeParameter child" unless parameter.kind.type_parameter?
            json.string(parameter.name.not_nil!)
          end
        end
      end
    when .type_parameter?
      raise "candidate TypeParameter is outside the nominal-declarations profile" unless nominal_profile
      json.field "kind", "TypeParameter"
      json.field "name", node.name.not_nil!
    when .nominal_body?
      raise "candidate NominalBody is outside the nominal-declarations profile" unless nominal_profile
      json.field "kind", "NominalBody"
      json.field "declarations" do
        emit_nominal_children(json, tree, node.children, profile)
      end
    when .enum_body?
      raise "candidate EnumBody is outside the nominal-declarations profile" unless nominal_profile
      json.field "kind", "EnumBody"
      json.field "members" do
        json.array do
          node.children.each do |member_ref|
            member = tree.resolve(member_ref)
            raise "candidate EnumBody contains a non-EnumMember child" unless member.kind.enum_member?
            raise "candidate EnumMember initializer is outside the nominal-declarations projection" unless member.children.empty?
            json.string(member.name.not_nil!)
          end
        end
      end
    when .enum_member?
      raise "candidate EnumMember is outside the nominal-declarations profile" unless nominal_profile
      raise "candidate EnumMember initializer is outside the nominal-declarations projection" unless node.children.empty?
      json.field "kind", "EnumMember"
      json.field "name", node.name.not_nil!
    when .module_def?
      raise "candidate ModuleDef is outside the nominal-declarations profile" unless nominal_profile
      children = node.children
      raise "candidate ModuleDef has an invalid child layout" unless children.size.in?(2..3)
      name_path = tree.resolve(children[0])
      raise "candidate ModuleDef name is not a Path" unless name_path.kind.path?
      cursor = 1
      type_parameters = nil
      if cursor < children.size && tree.resolve(children[cursor]).kind.type_parameter_list?
        type_parameters = children[cursor]
        cursor += 1
      end
      raise "candidate ModuleDef child layout has an unexpected role" unless cursor == children.size - 1
      body = tree.resolve(children.last)
      raise "candidate ModuleDef body is not a NominalBody" unless body.kind.nominal_body?
      validate_nominal_end_span!(tree, node)
      json.field "kind", "ModuleDef"
      json.field "name" do
        emit_node(json, tree, children[0], profile)
      end
      json.field "type_parameters" do
        if parameters = type_parameters
          emit_node(json, tree, parameters, profile)
        else
          json.null
        end
      end
      json.field "body" do
        emit_node(json, tree, children.last, profile)
      end
    when .class_def?
      raise "candidate ClassDef is outside the nominal-declarations profile" unless nominal_profile
      children = node.children
      raise "candidate ClassDef has an invalid child layout" unless children.size.in?(2..4)
      name_path = tree.resolve(children[0])
      raise "candidate ClassDef name is not a Path" unless name_path.kind.path?
      cursor = 1
      type_parameters = nil
      superclass = nil
      if cursor < children.size && tree.resolve(children[cursor]).kind.type_parameter_list?
        type_parameters = children[cursor]
        cursor += 1
      end
      if cursor < children.size && tree.resolve(children[cursor]).kind.path?
        superclass = children[cursor]
        cursor += 1
      end
      raise "candidate ClassDef child layout has an unexpected role" unless cursor == children.size - 1
      body = tree.resolve(children.last)
      raise "candidate ClassDef body is not a NominalBody" unless body.kind.nominal_body?
      validate_nominal_end_span!(tree, node)
      json.field "kind", "ClassDef"
      json.field "name" do
        emit_node(json, tree, children[0], profile)
      end
      json.field "type_parameters" do
        if parameters = type_parameters
          emit_node(json, tree, parameters, profile)
        else
          json.null
        end
      end
      json.field "superclass" do
        if parent = superclass
          emit_node(json, tree, parent, profile)
        else
          json.null
        end
      end
      json.field "is_struct", node.is_struct
      json.field "is_abstract", node.is_abstract
      json.field "body" do
        emit_node(json, tree, children.last, profile)
      end
    when .enum_def?
      raise "candidate EnumDef is outside the nominal-declarations profile" unless nominal_profile
      children = node.children
      raise "candidate EnumDef has an invalid child layout" unless children.size.in?(2..3)
      name_path = tree.resolve(children[0])
      raise "candidate EnumDef name is not a Path" unless name_path.kind.path?
      cursor = 1
      base = nil
      if cursor < children.size && tree.resolve(children[cursor]).kind.path?
        base = children[cursor]
        cursor += 1
      end
      raise "candidate EnumDef child layout has an unexpected role" unless cursor == children.size - 1
      body = tree.resolve(children.last)
      raise "candidate EnumDef body is not an EnumBody" unless body.kind.enum_body?
      validate_nominal_end_span!(tree, node)
      json.field "kind", "EnumDef"
      json.field "name" do
        emit_node(json, tree, children[0], profile)
      end
      json.field "base" do
        if base_path = base
          emit_node(json, tree, base_path, profile)
        else
          json.null
        end
      end
      json.field "body" do
        emit_node(json, tree, children.last, profile)
      end
    when .visibility_modifier?
      raise "candidate VisibilityModifier is outside the nominal-declarations profile" unless nominal_profile
      children = node.children
      raise "candidate VisibilityModifier must wrap exactly one child" unless children.size == 1
      visibility = node.visibility.not_nil!.to_s
      raise "candidate VisibilityModifier has unsupported visibility #{visibility}" unless visibility.in?("Private", "Protected")
      json.field "kind", "VisibilityModifier"
      json.field "visibility", visibility
      json.field "declaration" do
        emit_node(json, tree, children.first, profile)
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
nominal_type_schema = ARGV[2]? || "legacy-v1"
unless nominal_type_schema.in?("legacy-v1", "generic-types-v1", "generic-types-v2")
  raise ArgumentError.new("unknown nominal type schema: #{nominal_type_schema}")
end
if profile != "nominal-declarations" && nominal_type_schema != "legacy-v1"
  raise ArgumentError.new("nominal type schema is only valid for the nominal-declarations profile")
end
ParserSliceProjectionOptions.nominal_type_schema = nominal_type_schema
unless profile.in?("core", "functions", "source-unit", "nominal-declarations")
  raise ArgumentError.new("fixture profile does not match parser projection profile")
end
if profile_argument = ARGV[1]?
  unless profile_argument.in?("core", "functions", "source-unit", "nominal-declarations")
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
                emit_node(json, tree, tree.root, profile, allow_root_function_parameter_union: true)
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
