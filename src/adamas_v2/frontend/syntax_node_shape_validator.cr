require "set"

module AdamasV2
  private class SyntaxNodeShapeValidator
    @nodes : Array(SyntaxNode)
    @layout : SyntaxSourceLayout
    @is_a_predicate_validator : IsAPredicateShapeValidator
    @ternary_validator : TernaryShapeValidator
    @character_literal_validator : CharacterLiteralShapeValidator
    @method_keyword_separator_validator : MethodKeywordSeparatorShapeValidator
    @proc_literal_validator : ProcLiteralShapeValidator
    @symbol_literal_validator : SymbolLiteralShapeValidator
    @named_call_argument_validator : NamedCallArgumentShapeValidator
    @named_type_argument_validator : NamedTypeArgumentShapeValidator
    @exception_handler_validator : ExceptionHandlerShapeValidator
    @yield_validator : YieldShapeValidator
    @generic_application_validator : GenericApplicationShapeValidator
    @method_block_parameter_validator : MethodBlockParameterShapeValidator
    @typed_array_validator : TypedArrayLiteralValidator
    @nonempty_array_validator : NonemptyArrayLiteralValidator
    @nonempty_hash_validator : NonemptyHashLiteralValidator
    @custom_collection_validator : CustomCollectionLiteralValidator
    @prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator
    @macro_expression_source_shape_validator : MacroExpressionSourceShapeValidator
    @typeof_source_validator : TypeOfSourceValidator

    def initialize(
      revision : SourceRevision,
      nodes : Array(SyntaxNode),
      call_block_source_shape_validator : CallBlockSourceShapeValidator? = nil,
      prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator? = nil,
      source_layout : SyntaxSourceLayout? = nil,
      authorized_ffi_type_refs : Set(NodeRef) = Set(NodeRef).new,
      parent_index : Array(Int32)? = nil,
    )
      @nodes = nodes
      layout = source_layout || SyntaxSourceLayout.new(revision)
      @layout = layout
      source_shape_validator = call_block_source_shape_validator ||
                               CallBlockSourceShapeValidator.new(revision, layout, nodes)
      @prefix_loop_source_shape_validator = prefix_loop_source_shape_validator ||
                                            PrefixLoopSourceShapeValidator.new(revision, layout, nodes,
                                              IfChainSourceIndex.new(revision, nodes, layout.logical_word_starts, experimental_adamas: layout.experimental_adamas?))
      @macro_expression_source_shape_validator = MacroExpressionSourceShapeValidator.new(revision, layout, nodes)
      typed_literal_source_index = TypedLiteralSourceIndex.new(revision, nodes)
      @character_literal_validator = CharacterLiteralShapeValidator.new(revision)
      @method_keyword_separator_validator = MethodKeywordSeparatorShapeValidator.new(revision)
      @proc_literal_validator = ProcLiteralShapeValidator.new(revision, nodes, layout)
      @symbol_literal_validator = SymbolLiteralShapeValidator.new(revision)
      @named_call_argument_validator = NamedCallArgumentShapeValidator.new(revision)
      @named_type_argument_validator = NamedTypeArgumentShapeValidator.new(revision)
      @exception_handler_validator = ExceptionHandlerShapeValidator.new(revision, layout)
      @yield_validator = YieldShapeValidator.new(revision, layout, nodes)
      @generic_application_validator = GenericApplicationShapeValidator.new(revision)
      @method_block_parameter_validator = MethodBlockParameterShapeValidator.new(revision, authorized_ffi_type_refs)
      @is_a_predicate_validator = IsAPredicateShapeValidator.new(revision, layout, nodes)
      @ternary_validator = TernaryShapeValidator.new(revision, layout, nodes)
      @empty_typed_hash_validator = EmptyTypedHashValidator.new(revision, layout, typed_literal_source_index)
      delimited_list_source_index = DelimitedListSourceIndex.new(revision, nodes)
      @tuple_literal_validator = TupleLiteralValidator.new(revision, delimited_list_source_index, layout, nodes)
      @case_validator = CaseWhenOwnershipValidator.new(revision, layout, nodes, @tuple_literal_validator)
      @typeof_source_validator = TypeOfSourceValidator.new(revision, delimited_list_source_index, layout, nodes)
      @nonempty_array_validator = NonemptyArrayLiteralValidator.new(revision, delimited_list_source_index, layout, nodes)
      @typed_array_validator = TypedArrayLiteralValidator.new(
        revision,
        layout,
        typed_literal_source_index,
        delimited_list_source_index,
        @nonempty_array_validator,
      )
      @nonempty_hash_validator = NonemptyHashLiteralValidator.new(revision, delimited_list_source_index, layout, nodes)
      @custom_collection_validator = CustomCollectionLiteralValidator.new(revision, layout)
      @expression_validator = SyntaxNodeExpressionValidator.new(
        revision,
        layout,
        nodes,
        source_shape_validator,
        @prefix_loop_source_shape_validator,
        parent_index: parent_index
      )
      @declaration_validator = SyntaxNodeDeclarationValidator.new(revision, layout, nodes, authorized_ffi_type_refs)
      @callable_validator = SyntaxNodeCallableValidator.new(revision, layout, nodes)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      if node.external_parameter_name &&
         !node.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter)
        raise ArgumentError.new("external parameter-name metadata is only valid on method parameter nodes")
      end
      if !node.kind.in?(SyntaxNodeKind::NumberLiteral, SyntaxNodeKind::ClassVariable) && node.integer_literal
        raise ArgumentError.new("only NumberLiteral nodes may carry integer spelling metadata")
      end
      if !node.kind.number_literal? && node.float_literal
        raise ArgumentError.new("only NumberLiteral nodes may carry float spelling metadata")
      end
      if node.kind.number_literal? && node.integer_literal && node.float_literal
        raise ArgumentError.new("NumberLiteral nodes cannot carry both integer and float spelling metadata")
      end
      if node.kind.regex_literal?
        raise ArgumentError.new("RegexLiteral nodes require authored regex option metadata") if node.regex_options.nil?
      elsif !node.regex_options.nil?
        raise ArgumentError.new("regex option metadata is only valid on RegexLiteral nodes")
      end

      facts = SyntaxNodeShapeFacts.new(node)
      case node.kind
      when SyntaxNodeKind::NamedArgument
        @named_call_argument_validator.validate!(input)
      when SyntaxNodeKind::NamedTypeArgument
        @named_type_argument_validator.validate!(input)
      when SyntaxNodeKind::CharLiteral
        @character_literal_validator.validate!(input)
      when SyntaxNodeKind::SymbolLiteral
        @symbol_literal_validator.validate!(input)
      when SyntaxNodeKind::MethodKeywordSeparator
        @method_keyword_separator_validator.validate!(input)
      when SyntaxNodeKind::ProcLiteral, SyntaxNodeKind::ProcLiteralArrow, SyntaxNodeKind::ProcLiteralParameter, SyntaxNodeKind::ProcLiteralBody
        @proc_literal_validator.validate!(input)
      when SyntaxNodeKind::IsAPredicate
        @is_a_predicate_validator.validate!(input)
      when SyntaxNodeKind::RespondsToPredicate
        validate_responds_to_predicate!(node, input.children, facts)
      when SyntaxNodeKind::Membership
        validate_membership!(node, input.children, facts)
      when SyntaxNodeKind::Ternary
        @ternary_validator.validate!(node, input.children)
      when SyntaxNodeKind::HashLiteral
        @empty_typed_hash_validator.validate!(input)
      when SyntaxNodeKind::ArrayLiteral
        @typed_array_validator.validate!(input)
      when SyntaxNodeKind::TupleLiteral, SyntaxNodeKind::TuplePattern
        @tuple_literal_validator.validate!(input)
      when SyntaxNodeKind::NonemptyArrayLiteral
        @nonempty_array_validator.validate!(input)
      when SyntaxNodeKind::NonemptyHashLiteral
        @nonempty_hash_validator.validate!(input)
      when SyntaxNodeKind::TypedHashLiteral
        @nonempty_hash_validator.validate_typed!(input)
      when SyntaxNodeKind::CustomCollectionLiteral
        @custom_collection_validator.validate!(input)
      when SyntaxNodeKind::EnumPayloadField
        name = node.name
        name_span = node.name_span
        unless @layout.experimental_adamas? && name && name_span && input.children.size == 1 &&
               node.value.nil? && node.call_form.nil? && node.span.start_byte == name_span.start_byte &&
               input.children.first.kind.common_type_root? && node.span.end_byte == input.children.first.span.end_byte &&
               @layout.identifier_token_at?(name_span.start_byte, name_span.end_byte, name) &&
               @layout.valid_colon_gap?(name_span, input.children.first.span)
          raise ArgumentError.new("EnumPayloadField requires an exact named type declaration")
        end
      when SyntaxNodeKind::VariantApplication
        children = input.children
        unless @layout.experimental_adamas? && node.name.nil? && node.value.nil? && node.call_form.nil? &&
               children.size >= 2 && children.first.kind.path? && !children.first.path_is_absolute &&
               children[1..].all? { |child| ExpressionGrammar.ordinary_expression_kind?(child.kind) || child.kind.wildcard_pattern? } &&
               children.first.children.size >= 2 &&
               @layout.valid_generic_type_layout?(children.first.span, children[1..].map(&.span), node.span)
          raise ArgumentError.new("VariantApplication requires a qualified path and source-owned arguments")
        end
      when SyntaxNodeKind::GenericApplication
        @generic_application_validator.validate!(input)
      when SyntaxNodeKind::MethodBlockParameter, SyntaxNodeKind::ProcType, SyntaxNodeKind::ProcTypeInputs, SyntaxNodeKind::WildcardType
        @method_block_parameter_validator.validate!(input)
      when SyntaxNodeKind::Case, SyntaxNodeKind::WhenArm, SyntaxNodeKind::WhenHeader, SyntaxNodeKind::WhenBody, SyntaxNodeKind::ElseArm
        @case_validator.validate_shape!(input)
      when SyntaxNodeKind::BeginExpression, SyntaxNodeKind::ExceptionHandler, SyntaxNodeKind::RescueArm, SyntaxNodeKind::RescueTypeList,
           SyntaxNodeKind::ExceptionElseArm, SyntaxNodeKind::ExceptionEnsureArm
        @exception_handler_validator.validate!(input)
      when SyntaxNodeKind::Yield
        @yield_validator.validate!(input)
      when SyntaxNodeKind::MacroExpression, SyntaxNodeKind::MacroOutputExpression
        @macro_expression_source_shape_validator.validate!(node, input.children)
      when SyntaxNodeKind::Annotation
        @expression_validator.validate!(input, facts)
      when SyntaxNodeKind::TypeOf
        @typeof_source_validator.validate!(node, input.children, facts)
      when SyntaxNodeKind::MacroDef, SyntaxNodeKind::MacroSignature, SyntaxNodeKind::MacroParameter,
           SyntaxNodeKind::MacroSplatParameter,
           SyntaxNodeKind::MacroTemplateBody, SyntaxNodeKind::MacroTemplateText,
           SyntaxNodeKind::MacroTemplateOutput, SyntaxNodeKind::MacroTemplateExpression,
           SyntaxNodeKind::MacroTemplateIf, SyntaxNodeKind::MacroTemplateUnless, SyntaxNodeKind::MacroTemplateFor,
           SyntaxNodeKind::MacroTemplateElse, SyntaxNodeKind::MacroTemplateBegin, SyntaxNodeKind::MacroVar,
           SyntaxNodeKind::MacroTemplateForVariable
        @macro_expression_source_shape_validator.validate_template!(node, input.children)
      when SyntaxNodeKind::MultiAssign
        # MultiAssign is a statement-only node. Its explicit layout, payload,
        # target/value split, and source ownership are validated by the
        # dedicated pre-shape validators; it is intentionally not an ordinary
        # expression kind.
        nil
      when SyntaxNodeKind::LibDef, SyntaxNodeKind::LibBody, SyntaxNodeKind::LibFunctionDecl,
           SyntaxNodeKind::LibFunctionParameters, SyntaxNodeKind::LibFunctionParameter,
           SyntaxNodeKind::LibFunctionVarargs, SyntaxNodeKind::LibFunctionResult, SyntaxNodeKind::LibExternalName,
           SyntaxNodeKind::LibAggregateDef, SyntaxNodeKind::LibAggregateBody, SyntaxNodeKind::LibAggregateField
        # Lib source/shape and exact FFI type-role ownership are authenticated
        # by LibSourceOwnershipValidator; aggregate source ownership is checked
        # separately by LibAggregateOwnershipValidator.
        nil
      when SyntaxNodeKind::DiscardTarget
        unless input.children.empty? && facts.no_payload && facts.no_call_metadata &&
               node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty? &&
               @layout.valid_discard_target_token?(node.span)
          raise ArgumentError.new("DiscardTarget must be a payload-free exact underscore source leaf")
        end
      when SyntaxNodeKind::NamedConstraint
        validate_named_constraint!(node, input.children, facts)
      when SyntaxNodeKind::NoAllocRestriction
        AdamasFailureSyntax.validate_no_alloc_shape!(@layout, node, input.children, facts)
      when SyntaxNodeKind::NoRaiseRestriction
        AdamasFailureSyntax.validate_no_raise_shape!(@layout, node, input.children, facts)
      when SyntaxNodeKind::FailureRestriction, SyntaxNodeKind::FailureReturn
        AdamasFailureSyntax.validate_shape!(@layout, node, input.children, facts)
      when SyntaxNodeKind::WildcardPattern
        @case_validator.validate_shape!(input)
      when SyntaxNodeKind::BeginRescue, SyntaxNodeKind::BeginEnsure, SyntaxNodeKind::EnsureArm
        raise ArgumentError.new("legacy exception syntax nodes do not carry common handler authority")
      when SyntaxNodeKind::Nop, SyntaxNodeKind::Expressions, SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::NumberLiteral, SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral, SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast, SyntaxNodeKind::Var, SyntaxNodeKind::RangeLiteral, SyntaxNodeKind::Call, SyntaxNodeKind::CallWithBlock, SyntaxNodeKind::Block, SyntaxNodeKind::BlockArgument, SyntaxNodeKind::CallArgumentSplat, SyntaxNodeKind::Assign, SyntaxNodeKind::OpAssign, SyntaxNodeKind::ClassVariable, SyntaxNodeKind::SpecialVariable, SyntaxNodeKind::If, SyntaxNodeKind::While, SyntaxNodeKind::Until, SyntaxNodeKind::StringLiteral, SyntaxNodeKind::InterpolatedString, SyntaxNodeKind::CommandLiteral, SyntaxNodeKind::RegexLiteral, SyntaxNodeKind::StringInterpolationText, SyntaxNodeKind::StringInterpolationExpression, SyntaxNodeKind::Require, SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::ReadInstanceVar, SyntaxNodeKind::Unless, SyntaxNodeKind::Or, SyntaxNodeKind::Return, SyntaxNodeKind::Break, SyntaxNodeKind::Next, SyntaxNodeKind::And, SyntaxNodeKind::PointerOf, SyntaxNodeKind::ShorthandBlock, SyntaxNodeKind::ImplicitBlockReceiver, SyntaxNodeKind::WhenImplicitReceiver, SyntaxNodeKind::Not, SyntaxNodeKind::TryPropagation
        @expression_validator.validate!(input, facts)
      when SyntaxNodeKind::TypeName, SyntaxNodeKind::Path, SyntaxNodeKind::PathSegment, SyntaxNodeKind::NilableType, SyntaxNodeKind::PointerType, SyntaxNodeKind::StaticArrayType, SyntaxNodeKind::GenericType, SyntaxNodeKind::UnionType, SyntaxNodeKind::GroupedType, SyntaxNodeKind::TupleType, SyntaxNodeKind::TypeParameter, SyntaxNodeKind::TypeParameterList, SyntaxNodeKind::ForallTypeParameterList, SyntaxNodeKind::EnumMember, SyntaxNodeKind::NominalBody, SyntaxNodeKind::EnumBody, SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef, SyntaxNodeKind::EnumDef, SyntaxNodeKind::VisibilityModifier, SyntaxNodeKind::TypeDeclaration, SyntaxNodeKind::TypedLocalDeclaration, SyntaxNodeKind::TypeAlias, SyntaxNodeKind::LibTypeDef, SyntaxNodeKind::Include, SyntaxNodeKind::Extend, SyntaxNodeKind::AnnotationDef
        @declaration_validator.validate!(input, facts)
      when SyntaxNodeKind::FunctionDef, SyntaxNodeKind::FunctionSignature, SyntaxNodeKind::Parameter, SyntaxNodeKind::FunctionBody, SyntaxNodeKind::MethodDef, SyntaxNodeKind::AbstractMethodDef, SyntaxNodeKind::MethodSignature, SyntaxNodeKind::MethodParameter, SyntaxNodeKind::MethodSplatParameter, SyntaxNodeKind::InstanceVariableParameter, SyntaxNodeKind::MethodBody, SyntaxNodeKind::MethodSelfReceiver, SyntaxNodeKind::SelfType, SyntaxNodeKind::ParameterDefault
        @callable_validator.validate!(input, facts)
      else
        raise ArgumentError.new("unknown syntax node kind")
      end
    end

    private def validate_responds_to_predicate!(node : SyntaxNode, children : Array(SyntaxNode), facts : SyntaxNodeShapeFacts) : Nil
      unless children.size == 2 && facts.no_payload && facts.no_call_metadata && node.multi_assignment_layout.nil?
        raise ArgumentError.new("RespondsToPredicate requires a receiver, a selector operand and no payload")
      end
      receiver, operand = children
      selector_list = operand.kind.nonempty_array_literal? && !operand.children.empty? &&
                      operand.children.all? { |ref| @nodes[ref.index.to_i32].kind.symbol_literal? }
      unless ExpressionGrammar.ordinary_expression_kind?(receiver.kind) &&
             (operand.kind.symbol_literal? || selector_list) &&
             RespondsToPredicateSyntax.source_owned?(@layout, node.span, receiver.span, operand)
        raise ArgumentError.new("RespondsToPredicate requires the authored receiver and selector operand")
      end
    end

    private def validate_membership!(node : SyntaxNode, children : Array(SyntaxNode), facts : SyntaxNodeShapeFacts) : Nil
      negated = node.value == MembershipSyntax::NEGATED
      unless children.size == 2 && node.name.nil? && (node.value.nil? || negated) &&
             facts.no_call_metadata && node.multi_assignment_layout.nil?
        raise ArgumentError.new("Membership requires two operands and a supported relation tag")
      end
      left, right = children
      unless ExpressionGrammar.ordinary_expression_kind?(left.kind) && !left.kind.membership? &&
             node.span.start_byte == left.span.start_byte && node.span.end_byte == right.span.end_byte &&
             MembershipSyntax.rhs_start(@layout, left.span.end_byte, right.span.end_byte, negated) == right.span.start_byte &&
             MembershipSyntax.constants(right) { |ref| @nodes[ref.index.to_i32] }
        raise ArgumentError.new("Membership requires source-owned operands and the exact relation marker")
      end
    end

    private def validate_named_constraint!(node : SyntaxNode, children : Array(SyntaxNode), facts : SyntaxNodeShapeFacts) : Nil
      unless @layout.experimental_adamas? && facts.no_payload && facts.no_call_metadata &&
             node.header_span.nil? && node.multi_assignment_layout.nil? && node.block_parameters.empty? &&
             children.size == 2 && children.all? { |path| CallableTypeFormals.bare_segment(path) { |ref| @nodes[ref.index.to_i32] } }
        raise ArgumentError.new("NamedConstraint requires two bare type paths in the Adamas profile")
      end

      formal, contract = children.map(&.span)
      start = node.span.start_byte
      relation = @layout.skip_horizontal_only(formal.end_byte, contract.start_byte)
      unless start + 5 < formal.start_byte && @layout.identifier_token_at?(start, start + 5, "where") &&
             @layout.skip_horizontal_only(start + 5, formal.start_byte) == formal.start_byte &&
             relation && relation > formal.end_byte && relation + 2 < contract.start_byte &&
             @layout.identifier_token_at?(relation, relation + 2, "is") &&
             @layout.skip_horizontal_only(relation + 2, contract.start_byte) == contract.start_byte &&
             node.span.end_byte == contract.end_byte
        raise ArgumentError.new("NamedConstraint requires exact source-owned 'where T is Name' syntax")
      end
    end

    def validate_case_ownership!(parent_index : Array(Int32)) : Nil
      @case_validator.validate_ownership!(@nodes, parent_index)
    end
  end
end
