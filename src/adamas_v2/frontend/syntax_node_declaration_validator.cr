require "set"

module AdamasV2
  private class SyntaxNodeDeclarationValidator
    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
      @authorized_ffi_type_refs : Set(NodeRef) = Set(NodeRef).new,
    )
    end

    def validate!(input : SyntaxNodeShapeInput, facts : SyntaxNodeShapeFacts) : Nil
      node = input.node
      children = input.children
      no_payload = facts.no_payload
      no_declaration_metadata = facts.no_declaration_metadata
      no_call_metadata = facts.no_call_metadata
      case node.kind
      when .annotation_def?
        unless no_payload && node.name_span.nil? && node.call_form.nil? && node.end_span &&
               !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
               node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty? &&
               @layout.annotation_definition_node_matches?(node, children)
          raise ArgumentError.new("AnnotationDef requires an exact source-owned annotation/end pair and one Path child")
        end
      when .type_name?
        value = node.value
        unless children.empty? && node.name.nil? && no_call_metadata && value && !value.empty? && @layout.span_matches?(node.span, value)
          raise ArgumentError.new("TypeName requires one source-matching spelling and no children/name")
        end
      when .path?
        binder = AdamasGenericHeader.type_binder?(node)
        unless (no_payload || binder && node.name.nil?) && node.call_form.nil? && node.name_span.nil? && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
               children.size >= 1 && children.all?(&.kind.path_segment?) && valid_path_layout?(node, children)
          raise ArgumentError.new("Path requires ordered source-owned segments and valid absolute-path metadata")
        end
      when .union_type?
        unless no_payload && no_call_metadata && children.size >= 2 &&
               children.all? { |child| type_child?(child) && !child.kind.union_type? } &&
               @layout.valid_union_type_layout?(children, node.span)
          raise ArgumentError.new("UnionType requires ordered non-Union arms and one exact single-pipe gap between each arm")
        end
      when .grouped_type?
        child = children.first?
        unless no_payload && no_call_metadata && children.size == 1 && child && type_child?(child) &&
               @layout.valid_grouped_type_layout?(child.span, node.span)
          raise ArgumentError.new("GroupedType requires one type child and exact source-owned parentheses")
        end
      when .tuple_type?
        unless no_payload && no_call_metadata && node.header_span.nil? && node.multi_assignment_layout.nil? &&
               node.block_parameters.empty? && node.external_parameter_name.nil? && !children.empty? &&
               children.all? { |child| type_child?(child) } && @layout.valid_tuple_type_layout?(node, children)
          raise ArgumentError.new("TupleType requires ordered common type children and exact brace/comma source layout")
        end
      when .nilable_type?
        child = children.first?
        unless children.size == 1 && no_payload && no_declaration_metadata && no_call_metadata &&
               child && type_child?(child) && !child.kind.union_type? &&
               @layout.valid_nilable_type_layout?(child.span, node.span)
          raise ArgumentError.new("NilableType requires one type child and an exact horizontal-gap/question span")
        end
      when .pointer_type?
        child = children.first?
        unless children.size == 1 && no_payload && no_declaration_metadata && no_call_metadata &&
               child && type_child?(child) && !child.kind.union_type? &&
               @layout.valid_pointer_type_layout?(child.span, node.span)
          raise ArgumentError.new("PointerType requires one non-union type child and an exact authored asterisk suffix")
        end
      when .static_array_type?
        element = children[0]?
        size = children[1]?
        valid_element = element && element.kind.common_type_root?
        valid_size = if size && size.kind.number_literal?
                       size.children.empty?
                     elsif size && size.kind.common_type_root?
                       true
                     else
                       false
                     end
        unless children.size == 2 && no_payload && no_declaration_metadata && no_call_metadata &&
               element && size && valid_element && valid_size &&
               @layout.valid_static_array_type_layout?(element.span, size.span, node.span)
          raise ArgumentError.new("StaticArrayType requires one common element, one numeric or recursive common size, and exact authored brackets")
        end
      when .generic_type?
        base = children.first?
        arguments = children[1..]?
        named_arguments = arguments ? arguments.select(&.kind.named_type_argument?) : [] of SyntaxNode
        positional_arguments = arguments ? arguments.reject(&.kind.named_type_argument?) : [] of SyntaxNode
        valid_arguments = if named_arguments.empty?
                            arguments && arguments.all? do |argument|
                              argument.kind.generic_argument_root? || @authorized_ffi_type_refs.includes?(argument.ref)
                            end
                          else
                            positional_arguments.empty? && named_arguments.map(&.name).all? { |name| !name.nil? } &&
                              named_arguments.map(&.name).uniq.size == named_arguments.size
                          end
        unless (no_payload || AdamasGenericHeader.of_application?(node) && node.name.nil?) &&
               no_declaration_metadata && no_call_metadata && base && base.kind.path? &&
               arguments && !arguments.empty? && valid_arguments && valid_generic_type_layout?(node, base, arguments)
          raise ArgumentError.new("GenericType requires a Path base, ordered type arguments, and an exact adjacent source application")
        end
      when .path_segment?, .type_parameter?
        name = node.name
        valid_spelling = name ? valid_path_segment_spelling?(name) : false
        unless children.empty? && node.value.nil? && no_call_metadata && name && !name.empty? && valid_spelling && @layout.span_matches?(node.span, name)
          raise ArgumentError.new("declaration name leaves require one exact source spelling and no children")
        end
      when .enum_member?
        name = node.name
        valid_spelling = name ? valid_path_segment_spelling?(name) : false
        if node.value == "payload"
          name_span = node.name_span
          unless @layout.experimental_adamas? && name && valid_spelling && name_span && !children.empty? &&
                 children.all?(&.kind.enum_payload_field?) && node.span.start_byte == name_span.start_byte &&
                 @layout.identifier_token_at?(name_span.start_byte, name_span.end_byte, name) &&
                 @layout.valid_generic_type_layout?(name_span, children.map(&.span), node.span) &&
                 node.call_form.nil? && no_declaration_metadata
            raise ArgumentError.new("payload EnumMember requires source-owned field declarations")
          end
        elsif children.empty?
          unless node.name_span.nil? && node.value.nil? && no_call_metadata && name && !name.empty? &&
                 valid_spelling && @layout.span_matches?(node.span, name)
            raise ArgumentError.new("EnumMember requires one exact source spelling and no children")
          end
        else
          value = children.first?
          name_span = node.name_span
          unless children.size == 1 && node.call_form.nil? && no_declaration_metadata &&
                 node.value.nil? && node.integer_literal.nil? && node.float_literal.nil? &&
                 node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty? &&
                 node.external_parameter_name.nil? && node.regex_options.nil? && name && !name.empty? &&
                 valid_spelling && value && name_span &&
                 @layout.valid_enum_member_layout?(node, name, name_span, value)
            raise ArgumentError.new("EnumMember requires an exact source-owned name, '=' token, and one value child")
          end
          unless valid_enum_member_value_root?(value.not_nil!)
            raise ArgumentError.new("EnumMember value is outside the source-owned enum expression tier")
          end
        end
      when .type_parameter_list?
        names = children.map(&.name)
        unless no_payload && no_call_metadata && children.size >= 1 && children.all?(&.kind.type_parameter?) &&
               names.all? { |name| !name.nil? } && names.uniq.size == names.size && valid_delimited_name_list?(node.span, children, '(', ')')
          raise ArgumentError.new("TypeParameterList requires ordered type-parameter leaves in parentheses")
        end
      when .forall_type_parameter_list?
        names = children.map(&.name)
        unless no_payload && no_declaration_metadata && no_call_metadata && children.size >= 1 &&
               children.all?(&.kind.type_parameter?) && names.all? { |name| !name.nil? } &&
               names.uniq.size == names.size && valid_forall_type_parameter_list?(node.span, children)
          raise ArgumentError.new("ForallTypeParameterList requires ordered unique type-parameter leaves and exact source layout")
        end
      when .nominal_body?
        unless no_payload && no_call_metadata && valid_nominal_body_members?(input, children) && valid_body_span?(node.span, children, nil)
          raise ArgumentError.new("NominalBody requires ordered nominal declaration children")
        end
      when .enum_body?
        unless no_payload && no_call_metadata && valid_enum_body_members?(children) && valid_body_span?(node.span, children, nil)
          raise ArgumentError.new("EnumBody requires ordered enum-member, annotation, receiver-free method, or shared macro children")
        end
      when .module_def?
        end_span = node.end_span
        unless no_payload && node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && end_span &&
               (children.size == 2 || children.size == 3) && children.first.kind.path? && children.last.kind.nominal_body? &&
               (children.size == 2 || children[1].kind.type_parameter_list?) && @layout.span_matches_at?(node.span.start_byte, "module") && valid_nominal_owner_span?(node, children, end_span, "module", input.nominal_body_members, node.span.start_byte, false)
          raise ArgumentError.new("ModuleDef requires a name Path, optional type parameters, a body, and its owned end")
        end
      when .class_def?
        end_span = node.end_span
        unless no_payload && node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute && node.visibility.nil? && end_span &&
               valid_class_child_roles?(children) && valid_class_owner_span?(node, children, end_span, input.nominal_body_members)
          raise ArgumentError.new("ClassDef requires a name Path, optional type parameters/superclass, a body, and its owned end")
        end
      when .enum_def?
        end_span = node.end_span
        enum_start = @layout.export_declaration_keyword_start(node.span.start_byte, node.span.end_byte, "enum") || node.span.start_byte
        unless no_payload && node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && end_span &&
               (children.size == 2 || children.size == 3) && children.first.kind.path? && children.last.kind.enum_body? &&
               (children.size == 2 || children[1].kind.path?) && @layout.span_matches_at?(enum_start, "enum") && valid_nominal_owner_span?(node, children, end_span, "enum", input.nominal_body_members, enum_start, false)
          raise ArgumentError.new("EnumDef requires a name Path, optional base Path, a body, and its owned end")
        end
      when .visibility_modifier?
        visibility = node.visibility
        unless visibility && (visibility.private? || visibility.protected?)
          raise ArgumentError.new("VisibilityModifier requires declared private/protected metadata")
        end
        if children.size == 1 && constant_visibility_assignment?(children.first)
          validate_constant_visibility_shape!(node, children.first, visibility, no_payload)
        else
          unless no_payload && node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.end_span.nil? && children.size == 1 &&
                 (children.first.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef, SyntaxNodeKind::EnumDef,
                   SyntaxNodeKind::MethodDef, SyntaxNodeKind::AbstractMethodDef, SyntaxNodeKind::TypeAlias,
                   SyntaxNodeKind::MacroDef) || visibility_expression_child?(children.first)) &&
                 node.span.end_byte == children.first.span.end_byte && children.first.span.start_byte > node.span.start_byte &&
                 visibility_keyword_matches?(node, visibility) &&
                 valid_visibility_child_gap?(node, children.first, visibility)
            raise ArgumentError.new("VisibilityModifier requires one supported declaration and exact private/protected metadata")
          end
        end
      when .typed_local_declaration?
        target = children.first?
        type = children[1]?
        initializer = children[2]?
        target_name = target.try(&.name)
        valid_type_root = type && type_node?(type.kind)
        valid_layout = target && type &&
                       node.span.start_byte == target.span.start_byte &&
                       (initializer ? node.span.end_byte == initializer.span.end_byte : node.span.end_byte == type.span.end_byte) &&
                       @layout.valid_typed_local_colon_gap?(target.span.end_byte, type.span.start_byte) &&
                       (initializer ? @layout.valid_typed_local_initializer_gap?(type.span.end_byte, initializer.span.start_byte) : @layout.valid_typed_local_absent_initializer?(type.span.end_byte))
        valid_arity = children.size == 2 || children.size == 3
        unless valid_arity && target && target.kind.var? && target_name &&
               @layout.valid_identifier_spelling?(target_name, allow_suffix: false) && @layout.span_matches?(target.span, target_name) &&
               valid_type_root && (initializer.nil? || typed_local_initializer_node?(initializer)) && valid_layout &&
               no_payload && no_call_metadata
          raise ArgumentError.new("TypedLocalDeclaration requires [Var, recursive type, optional initializer] and exact source layout")
        end
      when .type_alias?
        unless no_payload && no_call_metadata && children.size == 2 &&
               children.first.kind.path? &&
               (type_node?(children.last.kind) || children.last.kind.proc_type?) &&
               @layout.valid_type_alias_layout?(node, children)
          raise ArgumentError.new("TypeAlias requires [one unqualified name Path, recursive type value] and exact source layout")
        end
      when .lib_type_def?
        name = children.first?
        value = children[1]?
        name_segments = name ? resolve_children(name) : [] of SyntaxNode
        unless no_payload && no_call_metadata && children.size == 2 && name && value &&
               name.kind.path? && !name.path_is_absolute && name.children.size == 1 &&
               name_segments.size == 1 && @layout.valid_constant_path_layout?(name, name_segments) &&
               (type_node?(value.kind) || value.kind.proc_type?) &&
               @layout.valid_lib_type_def_layout?(node, children, name_segments)
          raise ArgumentError.new("LibTypeDef requires [one unqualified constant Path, shared recursive type value] and exact source layout")
        end
      when .include?, .extend?
        target = children.first?
        keyword = node.kind.include? ? "include" : "extend"
        valid_target = target &&
                       (target.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType) ||
                        (target.kind.var? && target.name == "self" && target.children.empty? &&
                         @layout.span_matches?(target.span, "self")))
        unless no_payload && no_call_metadata && children.size == 1 && target &&
               valid_target &&
               node.span.end_byte == target.span.end_byte && node.span.start_byte <= target.span.start_byte &&
               @layout.keyword_matches_at?(node.span.start_byte, keyword) &&
               @layout.skip_complete_syntax_trivia(node.span.start_byte + keyword.bytesize, target.span.start_byte) == target.span.start_byte
          raise ArgumentError.new("Include/Extend requires one Path, GenericType, or source-owned self target and exact source layout")
        end
      when .type_declaration?
        valid_plain = children.size == 2 && children.first.kind.in?(SyntaxNodeKind::Var, SyntaxNodeKind::InstanceVariable) &&
                      type_node?(children.last.kind) && node.span.start_byte == children.first.span.start_byte &&
                      node.span.end_byte == children.last.span.end_byte && @layout.valid_colon_gap?(children.first.span, children.last.span)
        valid_property_default = children.size == 3 && children.first.kind.var? && type_node?(children[1].kind) &&
                                 self.class.property_initializer_kind?(children[2].kind) && node.span.start_byte == children.first.span.start_byte &&
                                 node.span.end_byte == children.last.span.end_byte &&
                                 @layout.valid_colon_gap?(children.first.span, children[1].span) &&
                                 valid_property_initializer_layout?(children[1].span, children[2].span)
        valid_instance_variable_initializer = children.size == 3 && children.first.kind.instance_variable? &&
                                              type_node?(children[1].kind) &&
                                              (SyntaxNodeExpressionValidator.ordinary_expression_kind?(children[2].kind) ||
                                               children[2].kind.assign?) &&
                                              node.span.start_byte == children.first.span.start_byte &&
                                              node.span.end_byte == children.last.span.end_byte &&
                                              @layout.valid_colon_gap?(children.first.span, children[1].span) &&
                                              valid_instance_variable_initializer_layout?(children[1].span, children[2].span)
        unless (valid_plain || valid_property_default || valid_instance_variable_initializer) && no_payload && no_call_metadata
          raise ArgumentError.new("TypeDeclaration requires a variable target, recursive type slot, and exact optional initializer layout")
        end
      end
    end

    private def typed_local_initializer_node?(node : SyntaxNode) : Bool
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(node.kind) ||
        node.kind.in?(SyntaxNodeKind::Expressions, SyntaxNodeKind::Block, SyntaxNodeKind::Assign, SyntaxNodeKind::Return)
    end

    private def type_node?(kind : SyntaxNodeKind) : Bool
      kind.common_type_root?
    end

    private def valid_enum_member_value_root?(value : SyntaxNode) : Bool
      return false unless SyntaxNodeExpressionValidator.ordinary_expression_kind?(value.kind)
      return false if value.kind.in?(SyntaxNodeKind::Or, SyntaxNodeKind::And, SyntaxNodeKind::RangeLiteral,
                        SyntaxNodeKind::Ternary, SyntaxNodeKind::Assign, SyntaxNodeKind::OpAssign, SyntaxNodeKind::MultiAssign)
      if value.kind.if? || value.kind.unless?
        keyword = value.kind.if? ? "if" : "unless"
        ending = value.end_span
        return false unless ending && ending.start_byte >= value.span.start_byte + keyword.bytesize.to_i64 &&
                            value.span.end_byte == ending.end_byte &&
                            @layout.keyword_matches_at?(value.span.start_byte, keyword) &&
                            @layout.keyword_span_matches?(ending, "end")
      end

      !(value.kind.call? && value.call_form == CallForm::Operator &&
        value.name.try { |name| name.in?("<", "<=", ">", ">=", "==", "!=", "<=>", "===", "=~", "!~") } == true)
    end

    private def resolve_children(node : SyntaxNode) : Array(SyntaxNode)
      node.children.map do |ref|
        child = @nodes[ref.index.to_i32]?
        raise ArgumentError.new("declaration validator received an unresolved child") unless child && child.ref == ref
        child
      end
    end

    private def type_child?(node : SyntaxNode) : Bool
      node.kind.common_type_root? || @authorized_ffi_type_refs.includes?(node.ref)
    end

    private def constant_visibility_assignment?(node : SyntaxNode) : Bool
      return false unless node.kind.assign?
      target = resolve_children(node).first?
      target.try(&.kind.path?) == true
    end

    private def visibility_expression_child?(node : SyntaxNode) : Bool
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(node.kind) ||
        node.kind.assign? || node.kind.control_transfer?
    end

    private def validate_constant_visibility_shape!(
      node : SyntaxNode,
      child : SyntaxNode,
      visibility : DeclarationVisibility,
      no_payload : Bool,
    ) : Nil
      keyword = visibility.private? ? "private" : "protected"
      unless no_payload && node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute &&
             !node.is_struct && !node.is_abstract && node.end_span.nil? &&
             node.span.end_byte == child.span.end_byte && child.span.start_byte > node.span.start_byte
        raise ArgumentError.new("VisibilityModifier requires one supported declaration and exact private/protected metadata")
      end
      unless @layout.visibility_keyword_token_at?(node.span.start_byte, node.span.start_byte + keyword.bytesize.to_i64, keyword)
        raise ArgumentError.new("nominal constant visibility wrapper requires source-matching private/protected metadata")
      end
      unless @layout.skip_horizontal_only(node.span.start_byte + keyword.bytesize, child.span.start_byte) == child.span.start_byte
        raise ArgumentError.new("nominal constant visibility wrapper requires a horizontal-only keyword gap")
      end
    end

    def self.property_initializer_kind?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::Expressions, SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::Var, SyntaxNodeKind::Call, SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral,
        SyntaxNodeKind::CharLiteral, SyntaxNodeKind::SymbolLiteral, SyntaxNodeKind::StringLiteral, SyntaxNodeKind::RegexLiteral, SyntaxNodeKind::Path, SyntaxNodeKind::ClassVariable,
        SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::ReadInstanceVar, SyntaxNodeKind::NilPredicate,
        SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast, SyntaxNodeKind::Or, SyntaxNodeKind::And, SyntaxNodeKind::Not,
        SyntaxNodeKind::TryPropagation, SyntaxNodeKind::HashLiteral, SyntaxNodeKind::NonemptyHashLiteral, SyntaxNodeKind::TypedHashLiteral,
        SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::TupleLiteral, SyntaxNodeKind::NonemptyArrayLiteral,
        SyntaxNodeKind::CustomCollectionLiteral)
    end

    private def valid_property_initializer_layout?(type : SourceSpan, value : SourceSpan) : Bool
      operator = @layout.skip_syntax_trivia(type.end_byte, value.start_byte)
      return false unless operator && operator < value.start_byte && @revision.byte_at(operator) == '='.ord.to_u8

      @layout.skip_syntax_trivia(operator + 1, value.start_byte) == value.start_byte
    end

    private def valid_instance_variable_initializer_layout?(type : SourceSpan, value : SourceSpan) : Bool
      operator = @layout.skip_horizontal_only(type.end_byte, value.start_byte)
      return false unless operator && operator < value.start_byte &&
                          @layout.operator_token_at?(operator, operator + 1, "=")

      @layout.skip_complete_syntax_trivia(operator + 1, value.start_byte) == value.start_byte
    end

    private def valid_nominal_body_members?(input : SyntaxNodeShapeInput, children : Array(SyntaxNode)) : Bool
      assignments = input.nominal_body_assignments
      assignment_index = 0
      children.each do |child|
        if child.kind.assign? || child.kind.op_assign?
          fact = assignments[assignment_index]?
          return false unless fact && fact.member.ref == child.ref && fact.target
          valid_target = if child.kind.assign?
                           fact.target.not_nil!.kind.in?(SyntaxNodeKind::Var, SyntaxNodeKind::ClassVariable,
                             SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::Path, SyntaxNodeKind::DiscardTarget)
                         else
                           fact.target.not_nil!.kind.class_variable?
                         end
          return false unless valid_target
          assignment_index += 1
        else
          next if child.kind.typed_local_declaration?
          if child.kind.if? || child.kind.unless?
            return false unless valid_nominal_postfix_control?(child)
          else
            return false unless child.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef, SyntaxNodeKind::EnumDef,
                                  SyntaxNodeKind::VisibilityModifier, SyntaxNodeKind::MethodDef, SyntaxNodeKind::AbstractMethodDef, SyntaxNodeKind::TypeDeclaration,
                                  SyntaxNodeKind::TypeAlias, SyntaxNodeKind::Include, SyntaxNodeKind::Extend, SyntaxNodeKind::MacroDef, SyntaxNodeKind::Call, SyntaxNodeKind::ClassVariable, SyntaxNodeKind::Var,
                                  SyntaxNodeKind::NumberLiteral, SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral,
                                  SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral, SyntaxNodeKind::ExpressionsParen,
                                  SyntaxNodeKind::ProcLiteral, SyntaxNodeKind::MacroTemplateBegin,
                                  SyntaxNodeKind::MacroTemplateIf, SyntaxNodeKind::MacroTemplateUnless,
                                  SyntaxNodeKind::Not, SyntaxNodeKind::Annotation, SyntaxNodeKind::AnnotationDef,
                                  SyntaxNodeKind::LibDef)
          end
        end
      end
      assignment_index == assignments.size
    end

    private def valid_nominal_postfix_control?(node : SyntaxNode) : Bool
      return false unless node.end_span.nil? && node.children.size == 3

      children = [] of SyntaxNode
      node.children.each do |ref|
        child = @nodes[ref.index.to_i32]?
        return false unless child && child.ref == ref
        children << child
      end
      condition = children[0]
      body = children[1]
      empty_else = children[2]
      SyntaxNodeExpressionValidator.postfix_control_node?(node, children) &&
        (body.kind.typed_local_declaration? || body.kind.visibility_modifier?) &&
        empty_else.kind.nop? && empty_else.children.empty? &&
        empty_else.span.start_byte == condition.span.end_byte &&
        empty_else.span.end_byte == condition.span.end_byte
    end

    private def valid_enum_body_members?(children : Array(SyntaxNode)) : Bool
      children.all? do |child|
        child.kind.enum_member? || child.kind.annotation? || (child.kind.method_def? && child.children.size == 2) ||
          child.kind.in?(SyntaxNodeKind::MacroExpression, SyntaxNodeKind::MacroOutputExpression,
            SyntaxNodeKind::MacroTemplateIf, SyntaxNodeKind::MacroTemplateUnless,
            SyntaxNodeKind::MacroTemplateFor, SyntaxNodeKind::MacroTemplateBegin)
      end
    end

    private def valid_class_child_roles?(children : Array(SyntaxNode)) : Bool
      return false unless children.size >= 2 && children.size <= 4 && children.first.kind.path? && children.last.kind.nominal_body?

      middle = children[1...-1]
      case middle.size
      when 0
        true
      when 1
        middle.first.kind.type_parameter_list? || middle.first.kind.path?
      when 2
        middle[0].kind.type_parameter_list? && middle[1].kind.path?
      else
        false
      end
    end

    private def valid_class_owner_span?(node : SyntaxNode, children : Array(SyntaxNode), end_span : SourceSpan, body_children : Array(SyntaxNode)) : Bool
      return false if node.is_struct && node.is_abstract

      keyword = node.is_struct ? "struct" : "class"
      keyword_start = if node.is_struct
                        @layout.export_declaration_keyword_start(node.span.start_byte, node.span.end_byte, keyword) || node.span.start_byte
                      else
                        node.span.start_byte
                      end
      if node.is_abstract
        return false unless @layout.keyword_matches_at?(keyword_start, "abstract")
        keyword_start += "abstract".bytesize
        next_keyword = @layout.skip_complete_syntax_trivia(keyword_start, node.span.end_byte)
        return false unless next_keyword && @layout.keyword_matches_at?(next_keyword, "class")
        keyword_start = next_keyword
      end
      return false unless @layout.span_matches_at?(keyword_start, keyword)
      valid_nominal_owner_span?(node, children, end_span, keyword, body_children, keyword_start, node.is_abstract)
    end

    private def valid_nominal_owner_span?(node : SyntaxNode, children : Array(SyntaxNode), end_span : SourceSpan, keyword : String, body_children : Array(SyntaxNode), keyword_start : Int64, abstract_owner : Bool) : Bool
      end_is_owned = if abstract_owner
                       @layout.keyword_span_matches?(end_span, "end") &&
                         @layout.keyword_matches_at?(node.span.end_byte - "end".bytesize, "end")
                     else
                       @layout.span_matches?(end_span, "end") &&
                         @layout.span_matches_at?(node.span.end_byte - "end".bytesize, "end")
                     end
      return false unless end_span.start_byte >= node.span.start_byte && end_is_owned &&
                          node.span.end_byte == end_span.end_byte &&
                          node.span.start_byte <= children.first.span.start_byte &&
                          children.last.span.end_byte <= end_span.start_byte
      if abstract_owner
        name_start = @layout.skip_horizontal_only(keyword_start + keyword.bytesize.to_i64, children.first.span.start_byte)
        return false unless name_start == children.first.span.start_byte
      else
        return false unless node.span.start_byte + keyword.bytesize.to_i64 <= children.first.span.start_byte
      end

      body = children.last
      return false unless valid_body_span?(body.span, body_children, end_span.start_byte)
      return false unless body.span.start_byte >= children[0...-1].last.span.end_byte

      if abstract_owner
        body_tail = if body_children.empty?
                      children[0...-1].last.span.end_byte
                    else
                      body_children.last.span.end_byte
                    end
        return false unless @layout.skip_complete_control_separators(body_tail, end_span.start_byte) == end_span.start_byte
      end

      if body_children.empty?
        return false unless body.span.start_byte == end_span.start_byte
      else
        return false unless body.span.end_byte <= end_span.start_byte && body.span.start_byte == body_children.first.span.start_byte && body.span.end_byte == body_children.last.span.end_byte
      end
      true
    end

    private def visibility_keyword_matches?(node : SyntaxNode, visibility : DeclarationVisibility) : Bool
      keyword = visibility.private? ? "private" : "protected"
      @layout.visibility_keyword_token_at?(node.span.start_byte, node.span.start_byte + keyword.bytesize.to_i64, keyword)
    end

    private def valid_visibility_child_gap?(node : SyntaxNode, child : SyntaxNode, visibility : DeclarationVisibility) : Bool
      keyword = visibility.private? ? "private" : "protected"
      gap_start = node.span.start_byte + keyword.bytesize.to_i64
      if child.kind.macro_def? || (child.kind.class_def? && child.is_abstract)
        @layout.skip_horizontal_only(gap_start, child.span.start_byte) == child.span.start_byte
      else
        @layout.skip_syntax_trivia(gap_start, child.span.start_byte) == child.span.start_byte
      end
    end

    private def valid_body_span?(span : SourceSpan, children : Array(SyntaxNode), owner_end : Int64?) : Bool
      if children.empty?
        span.start_byte == span.end_byte && (!owner_end || span.start_byte <= owner_end.not_nil!)
      else
        span.start_byte == children.first.span.start_byte && span.end_byte == children.last.span.end_byte &&
          (!owner_end || span.end_byte <= owner_end.not_nil!)
      end
    end

    private def valid_path_layout?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      if AdamasGenericHeader.type_binder?(node)
        return false unless @layout.experimental_adamas? && !node.path_is_absolute && children.size == 1 &&
                            children.first.span.end_byte == node.span.end_byte
        return AdamasGenericHeader.type_binder_gap?(@layout, node.span.start_byte, children.first.span.start_byte)
      end
      @layout.valid_constant_path_layout?(node, children)
    end

    private def valid_generic_type_layout?(node : SyntaxNode, base : SyntaxNode, arguments : Array(SyntaxNode)) : Bool
      if AdamasGenericHeader.of_application?(node)
        return false unless @layout.experimental_adamas? && arguments.size == 1 && base.value.nil? &&
                            base.span.start_byte == node.span.start_byte && arguments.first.span.end_byte == node.span.end_byte
        name = CallableTypeFormals.bare_segment(base) { |ref| @nodes[ref.index.to_i32] }.try(&.name)
        return name == "Array" && AdamasGenericHeader.array_application_gap?(@layout, base.span.end_byte, arguments.first.span.start_byte)
      end
      @layout.valid_generic_type_layout?(base.span, arguments.map(&.span), node.span)
    end

    private def valid_path_segment_spelling?(spelling : String) : Bool
      chars = spelling.chars
      return false if chars.empty?
      first = chars.first
      return false unless first.uppercase? || first.titlecase?
      chars[1..].all? { |char| @layout.valid_identifier_part?(char.ord) }
    end

    private def valid_delimited_name_list?(span : SourceSpan, children : Array(SyntaxNode), opening : Char, closing : Char) : Bool
      return false unless span.end_byte - span.start_byte >= 2 && @revision.byte_at(span.start_byte) == opening.ord.to_u8 &&
                          @revision.byte_at(span.end_byte - 1) == closing.ord.to_u8

      cursor = span.start_byte + 1
      children.each_with_index do |child, index|
        start = @layout.skip_horizontal_only(cursor, child.span.start_byte)
        name = child.name
        return false unless start == child.span.start_byte && name && valid_path_segment_spelling?(name)
        cursor = child.span.end_byte
        if index < children.size - 1
          comma = @layout.skip_horizontal_only(cursor, span.end_byte - 1)
          return false unless comma && comma < span.end_byte - 1 && @revision.byte_at(comma) == ','.ord.to_u8
          cursor = comma + 1
        else
          comma = @layout.skip_horizontal_only(cursor, span.end_byte - 1)
          if comma && comma < span.end_byte - 1 && @revision.byte_at(comma) == ','.ord.to_u8
            cursor = comma + 1
          end
        end
      end
      close = @layout.skip_horizontal_only(cursor, span.end_byte - 1)
      close == span.end_byte - 1
    end

    private def valid_forall_type_parameter_list?(span : SourceSpan, children : Array(SyntaxNode)) : Bool
      return false unless span.start_byte < span.end_byte && @layout.span_matches_at?(span.start_byte, "forall") &&
                          @layout.line_terminator_free?(span.start_byte, span.end_byte)

      cursor = span.start_byte + "forall".bytesize.to_i64
      first = children.first
      first_start = @layout.skip_horizontal_only(cursor, first.span.start_byte)
      return false unless first_start && first_start == first.span.start_byte && first_start > cursor

      children.each_with_index do |child, index|
        name = child.name
        return false unless name && valid_path_segment_spelling?(name) && @layout.span_matches?(child.span, name)
        cursor = child.span.end_byte
        if index < children.size - 1
          comma = @layout.skip_horizontal_only(cursor, span.end_byte)
          return false unless comma && comma < span.end_byte && @revision.byte_at(comma) == ','.ord.to_u8
          cursor = comma + 1
          following = children[index + 1]
          start = @layout.skip_horizontal_only(cursor, following.span.start_byte)
          return false unless start == following.span.start_byte
        end
      end

      cursor == span.end_byte
    end
  end
end
