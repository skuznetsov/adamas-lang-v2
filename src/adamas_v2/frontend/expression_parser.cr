module AdamasV2
  # Shared ordinary expression grammar. Prefix conditionals use the same
  # expression parser and caller-supplied statement continuations as statements.
  private class ExpressionParser
    @session : ParseSession
    @numeric_literals : NumericLiteralParser
    @scalar_control_expression : Proc(ParseToken, StatementContext, StatementSlot?, ExpressionParseContext, NodeRef?)?
    @prefix_statement_slot : StatementSlot?
    @prefix_statement_start_byte : Int64?
    @statement_slot : StatementSlot?
    @statement_start_byte : Int64?
    @statement_context : StatementContext
    @active_expression_parse_context : ExpressionParseContext?
    @paths : PathParser
    @annotations : AnnotationParser
    @type_of : TypeOfParser
    @types : TypeParser
    @generic_applications : GenericApplicationParser
    @is_a_predicates : IsAPredicateParser
    @responds_to_predicates : RespondsToPredicateParser
    @nil_predicates : NilPredicateParser
    @casts : CastParser
    @index_accesses : IndexAccessParser
    @call_argument_splats : CallArgumentSplatParser
    @out_arguments : OutArgumentParser
    @index_reads : IndexReadParser
    @index_writes : IndexWriteParser
    @plain_assignments : PlainAssignmentParser
    @range_expressions : RangeExpressionParser
    @common_transfers : CommonTransferAtomParser
    @pointer_of : PointerOfParser
    @transfer_entry_guard : CommonTransferEntryGuard
    @empty_typed_hashes : EmptyTypedHashParser
    @brace_literals : BraceLiteralParser
    @empty_typed_arrays : EmptyTypedArrayParser
    @nonempty_arrays : NonemptyArrayLiteralParser
    @ternary_parser : TernaryParser
    @op_assignments : OpAssignmentParser
    @postfix_controls : PostfixControlParser
    @shorthand_blocks : ShorthandBlockParser
    @arithmetic : NominalArithmeticParser
    @block_parameter_parser : BlockParameterParser
    @brace_call_blocks : BraceCallBlockSyntaxParser
    @string_interpolations : StringInterpolationParser
    @regex_literals : RegexLiteralParser
    @proc_literals : ProcLiteralParser
    @statement_continuation : StatementContinuation
    @begin_rescue_parser : BeginRescueParser
    @macro_expressions : MacroExpressionParser
    @yield_expressions : YieldExpressionParser
    @typed_local_declarations : TypedLocalDeclarationParser

    def initialize(
      @session : ParseSession,
      statement_continuation : StatementContinuation? = nil,
      @scalar_control_expression : Proc(ParseToken, StatementContext, StatementSlot?, ExpressionParseContext, NodeRef?)? = nil,
    )
      @prefix_statement_slot = nil
      @prefix_statement_start_byte = nil
      @statement_slot = nil
      @statement_start_byte = nil
      @statement_context = StatementContext::TopLevel
      @active_expression_parse_context = nil
      @statement_continuation = statement_continuation || ->(context : StatementContext, slot : StatementSlot) { parse(context) }
      @numeric_literals = NumericLiteralParser.new(@session)
      @paths = PathParser.new(@session)
      @annotations = AnnotationParser.new(
        @session,
        @paths,
        ->(opening : ParseToken, context : StatementContext, expression_context : ExpressionParseContext) do
          parse_annotation_arguments(opening, context, expression_context)
        end
      )
      @type_of = TypeOfParser.new(
        @session,
        ->(context : StatementContext, expression_context : ExpressionParseContext) do
          parse(context, expression_parse_context: expression_context)
        end
      )
      @types = TypeParser.new(
        @session,
        @paths,
        @type_of,
        -> { @statement_context },
        -> { @active_expression_parse_context || ExpressionParseContext.new }
      )
      @typed_local_declarations = TypedLocalDeclarationParser.new(@session, @types)
      @generic_applications = GenericApplicationParser.new(@session, @types)
      @is_a_predicates = IsAPredicateParser.new(@session, @types)
      @responds_to_predicates = RespondsToPredicateParser.new(@session)
      @nil_predicates = NilPredicateParser.new(@session)
      @casts = CastParser.new(@session, @types)
      @index_accesses = IndexAccessParser.new(@session)
      @call_argument_splats = CallArgumentSplatParser.new(@session)
      @out_arguments = OutArgumentParser.new(@session)
      @index_reads = IndexReadParser.new(@session)
      @index_writes = IndexWriteParser.new(@session)
      @plain_assignments = PlainAssignmentParser.new(
        @session,
        UninitializedValueParser.new(@session, @types, -> { @active_expression_parse_context || ExpressionParseContext.new })
      )
      @range_expressions = RangeExpressionParser.new(
        @session,
        ->(value : ExpressionValue, expression_context : ExpressionParseContext) { materialize_expression_value(value, expression_context) }
      )
      @common_transfers = CommonTransferAtomParser.new(@session)
      @pointer_of = PointerOfParser.new(@session)
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
      @empty_typed_hashes = EmptyTypedHashParser.new(@session, @types)
      parse_expression = ->(body_context : StatementContext, expression_context : ExpressionParseContext) do
        parse(body_context, expression_parse_context: expression_context)
      end
      @brace_literals = BraceLiteralParser.new(@session, @types, parse_expression)
      @empty_typed_arrays = EmptyTypedArrayParser.new(@session, @types)
      @nonempty_arrays = NonemptyArrayLiteralParser.new(@session, parse_expression, @types)
      @ternary_parser = TernaryParser.new(@session)
      @op_assignments = OpAssignmentParser.new(@session, @plain_assignments)
      @postfix_controls = PostfixControlParser.new(@session)
      @shorthand_blocks = ShorthandBlockParser.new(@session)
      @block_parameter_parser = BlockParameterParser.new(@session)
      @brace_call_blocks = BraceCallBlockSyntaxParser.new(@session, @block_parameter_parser)
      @string_interpolations = StringInterpolationParser.new(
        @session,
        parse_expression
      )
      @regex_literals = RegexLiteralParser.new(@session, parse_expression)
      @proc_literals = ProcLiteralParser.new(@session, @types, @statement_continuation)
      @begin_rescue_parser = BeginRescueParser.new(@session)
      @yield_expressions = YieldExpressionParser.new(
        @session,
        ->(context : StatementContext, expression_context : ExpressionParseContext) do
          parse_value_required(context, "yield argument", expression_context)
        end
      )
      @arithmetic = NominalArithmeticParser.new(
        @session,
        ->(context : StatementContext, expression_context : ExpressionParseContext) { parse_atom_with_postfix(context, expression_context) },
        ->(receiver : NodeRef, context : StatementContext, expression_context : ExpressionParseContext) { parse_receiver_postfix(receiver, context, expression_context) },
        ->(value : ExpressionValue, expression_context : ExpressionParseContext) { materialize_expression_value(value, expression_context) }
      )
      @macro_expressions = MacroExpressionParser.new(
        @session,
        ->(context : StatementContext, expression_context : ExpressionParseContext) do
          parse(context, expression_parse_context: expression_context)
        end,
        ->(context : StatementContext, slot : StatementSlot, expression_context : ExpressionParseContext) do
          parse_macro_statement(context, slot, expression_context)
        end
      )
    end

    def macro_template_control_parser=(parser : MacroTemplateControlContinuation) : Nil
      @macro_expressions.template_control_parser = parser
    end

    def validated_class_variable_name(token : ParseToken) : String
      unless token.kind.class_variable? && SyntaxSourceLayout.new(@session.revision).valid_class_variable_spelling?(token.value)
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected a class-variable identifier")
      end
      token.value
    end

    def parse(
      context : StatementContext,
      not_operand_finisher : NotOperandFinisher? = nil,
      statement_slot : StatementSlot? = nil,
      root_local_assignment_rhs : PlainAssignmentRhs? = nil,
      instance_variable_assignment_rhs : PlainAssignmentRhs? = nil,
      expression_parse_context : ExpressionParseContext? = nil,
    ) : NodeRef
      active_expression_parse_context = expression_parse_context || ExpressionParseContext.new
      root_item = @session.expression_start_item(context)
      root_token = root_item.as?(ParseToken)
      invocation_start_byte = root_token.try(&.span.start_byte)
      with_expression_invocation(context, statement_slot, active_expression_parse_context) do
        parse_inner(
          context,
          active_expression_parse_context,
          not_operand_finisher,
          invocation_start_byte,
          root_local_assignment_rhs,
          instance_variable_assignment_rhs
        )
      end
    end

    # Lib bodies admit annotation applications as direct members. Keep this
    # entry on the same invocation, lexer, and expression-context path used by
    # ordinary annotation atoms, without parsing a trailing postfix expression.
    def parse_annotation_application(
      opening : ParseToken,
      context : StatementContext,
      statement_slot : StatementSlot?,
      statements : StatementContinuation,
    ) : NodeRef
      body_context = value_call_block_body_context(context)
      expression_parse_context = call_block_expression_context(
        ExpressionParseContext.new,
        statements,
        true,
        body_context
      )
      with_expression_invocation(context, statement_slot, expression_parse_context) do
        @session.with_brace_call_block_tokens do
          @session.with_empty_typed_hash_preflight do
            @annotations.parse_application(opening, context, expression_parse_context)
          end
        end
      end
    end

    # Enum values use Crystal's logical-or parser entry, which is the bitwise
    # `|`/`^` tier. This keeps the surrounding expression parser and binding
    # environment active while leaving comparisons, ranges, ternaries, and
    # assignments for the enum member owner to reject as trailing syntax.
    def parse_enum_member_value(context : StatementContext, statements : StatementContinuation) : NodeRef
      call_block_body_context = value_call_block_body_context(context)
      expression_parse_context = call_block_expression_context(
        ExpressionParseContext.new,
        statements,
        true,
        call_block_body_context
      )
      with_expression_invocation(context, nil, expression_parse_context) do
        @session.with_brace_call_block_tokens do
          @session.with_empty_typed_hash_preflight do
            value = parse_bitwise_or_xor(context, expression_parse_context)
            materialize_expression_value(value, expression_parse_context)
          end
        end
      end
    end

    private def with_expression_invocation(
      context : StatementContext,
      statement_slot : StatementSlot?,
      expression_parse_context : ExpressionParseContext,
      &block : -> NodeRef
    ) : NodeRef
      previous_slot = @prefix_statement_slot
      previous_start = @prefix_statement_start_byte
      previous_statement_slot = @statement_slot
      previous_statement_start = @statement_start_byte
      previous_statement_context = @statement_context
      previous_expression_parse_context = @active_expression_parse_context
      root_item = @session.expression_start_item(context)
      root_token = root_item.as?(ParseToken)
      @statement_slot = statement_slot
      @statement_start_byte = root_token.try(&.span.start_byte)
      @statement_context = context
      @active_expression_parse_context = expression_parse_context
      if root_token && root_token.kind.keyword? && root_token.value.in?("if", "unless")
        @prefix_statement_slot = statement_slot
        @prefix_statement_start_byte = root_token.span.start_byte
      else
        @prefix_statement_slot = nil
        @prefix_statement_start_byte = nil
      end
      begin
        yield
      ensure
        @prefix_statement_slot = previous_slot
        @prefix_statement_start_byte = previous_start
        @statement_slot = previous_statement_slot
        @statement_start_byte = previous_statement_start
        @statement_context = previous_statement_context
        @active_expression_parse_context = previous_expression_parse_context
      end
    end

    private def parse_inner(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
      invocation_start_byte : Int64? = nil,
      root_local_assignment_rhs : PlainAssignmentRhs? = nil,
      instance_variable_assignment_rhs : PlainAssignmentRhs? = nil,
    ) : NodeRef
      @session.with_brace_call_block_tokens do
        @session.with_empty_typed_hash_preflight do
          value = @session.with_ternary_delimiters do
            first_endpoint = true
            parsed = @range_expressions.parse(context, expression_parse_context) do
              if first_endpoint
                first_endpoint = false
                parse_or(context, expression_parse_context, not_operand_finisher)
              else
                parse_or(context, expression_parse_context)
              end
            end
            if question = @session.current_token
              if question.kind.question?
                condition = materialize_expression_value(parsed, expression_parse_context)
                @transfer_entry_guard.reject_direct_transfer_expression!(condition, "ternary condition")
                parsed = ExpressionValue.node(@ternary_parser.parse_after_condition(
                  condition,
                  -> { parse_ternary_arm(context, expression_parse_context) },
                  reject_unspaced_symbol_fallback: true
                ))
              end
            end
            parsed
          end

          if target = value.assignment_target
            if assignment = @session.current_token
              if assignment.kind.assign?
                value = ExpressionValue.node(@plain_assignments.parse(target, context) do |selected_target, selected_assignment, rhs_context|
                  if root_local_assignment_rhs && selected_target.kind.local? &&
                     selected_target.span.start_byte == invocation_start_byte
                    root_local_assignment_rhs.call(selected_target, selected_assignment, rhs_context)
                  elsif instance_variable_assignment_rhs && selected_target.kind.instance_variable? &&
                        selected_target.span.start_byte == invocation_start_byte
                    instance_variable_assignment_rhs.call(selected_target, selected_assignment, rhs_context)
                  else
                    parse(rhs_context, expression_parse_context: expression_parse_context)
                  end
                end)
              elsif multi_assignment_start?(target, assignment)
                multi_assignments = MultiAssignmentParser.new(@session, @plain_assignments)
                value = ExpressionValue.node(multi_assignments.parse(target, context) do |rhs_context|
                  parse_value_required(rhs_context, "assignment RHS", expression_parse_context)
                end)
              elsif operator = @op_assignments.operator_after_ignored
                value = ExpressionValue.node(@op_assignments.parse(
                  target,
                  operator,
                  context,
                  ->(rhs_context : StatementContext) { parse(rhs_context, expression_parse_context: expression_parse_context) }
                ))
              else
                value = ExpressionValue.node(materialize_expression_value(value, expression_parse_context))
              end
            else
              value = ExpressionValue.node(materialize_expression_value(value, expression_parse_context))
            end
          end

          unless value.assignment_target
            if unowned_assignment = @session.current_token
              if unowned_assignment.kind.assign?
                if left = value.node_ref
                  left_node = @session.node_for(left)
                  if left_node.kind.call? &&
                     left_node.call_form == CallForm::Receiver &&
                     left_node.children.size == 1
                    @session.unsupported(
                      unowned_assignment.span,
                      "receiver property assignment is outside the parser slice"
                    )
                  end
                  if @session.path_node?(left) && !@session.definition_scope? && !@session.constant_assignment_rhs?
                    @session.unsupported(
                      unowned_assignment.span,
                      "Path assignment targets are outside the parser slice"
                    )
                  end
                end
                @session.reject(
                  unowned_assignment.span,
                  ParseIssueCode::InvalidAssignmentTarget,
                  "'=' requires an eligible assignment target"
                )
              end
            end
          end

          expression = materialize_expression_value(value, expression_parse_context)
          if operator = @op_assignments.operator_after_ignored
            left_node = @session.node_for(expression)
            if left_node.kind.call? &&
               left_node.call_form == CallForm::Receiver &&
               left_node.children.size == 1
              @session.unsupported(
                operator.span,
                "receiver property compound assignment is outside the parser slice"
              )
            end
            @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "compound assignment requires an eligible assignment target")
          end
          expression
        end
      end
    end

    # Specialized nominal initializer adapters use the same assignment production.
    def parse_plain_assignment(
      target : ParseToken,
      context : StatementContext,
      &parse_rhs : PlainAssignmentTarget, ParseToken, StatementContext -> NodeRef
    ) : NodeRef
      assignment_target = if target.kind.underscore?
                            PlainAssignmentTarget.discard(target)
                          elsif ContextualNameGrammar.local_assignment_target?(target.kind, target.value)
                            PlainAssignmentTarget.local(target)
                          elsif target.kind.instance_variable?
                            PlainAssignmentTarget.instance_variable(target)
                          elsif target.kind.class_variable?
                            PlainAssignmentTarget.class_variable(target)
                          else
                            @session.reject(target.span, ParseIssueCode::InvalidAssignmentTarget, "unsupported assignment target")
                          end
      @plain_assignments.parse(assignment_target, context) do |selected_target, assignment, rhs_context|
        yield selected_target, assignment, rhs_context
      end
    end

    # A leading-dot call has a distinct receiver role in a subject-bearing
    # When condition. Parse exactly its root call here; do not seed the
    # ordinary receiver-postfix loop, which would silently admit a suffix chain.
    def parse_when_condition(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : NodeRef
      if token = @session.expression_start_item(context).as?(ParseToken)
        return parse_when_implicit_receiver_call(token, context, expression_parse_context) if token.kind.dot?
      end
      parse(context, expression_parse_context: expression_parse_context)
    end

    private def parse_when_implicit_receiver_call(
      dot : ParseToken,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      @session.consume_item
      name = @session.with_floor_division_tokens do
        selector = @session.current_token
        unless selector && (generic_receiver_method_name?(selector, expression_parse_context.macro_names?) ||
               ContextualNameGrammar.when_receiver_operator_name?(selector.kind, selector.value) ||
               selector.kind.bang? && selector.value == "!")
          if selector && selector.value.in?("as", "as?", "is_a?", "responds_to?", "nil?")
            @session.unsupported(selector.span, "'#{selector.value}' on the When receiver is outside the parser slice")
          end
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a method name after the When receiver dot")
        end
        unless selector.span.start_byte == dot.span.end_byte
          @session.unsupported(dot.span, "When implicit receiver dot must be immediately adjacent to its method name")
        end

        if selector.kind.bang? && selector.value == "!"
          @session.unsupported(selector.span, "specialized When receiver operator forms are outside the source-owned syntax slice")
        end

        if selector.value.in?("as", "as?", "is_a?", "responds_to?", "nil?")
          @session.unsupported(selector.span, "specialized When receiver forms are outside the source-owned syntax slice")
        end

        @session.consume_item
        selector
      end

      marker = @session.append(
        SyntaxNodeKind::WhenImplicitReceiver,
        @session.source_span(dot.span.start_byte, dot.span.start_byte)
      )
      if opening = @session.current_token
        if opening.kind.left_paren?
          arguments, closing, shorthand = parse_arguments(opening, context)
          if shorthand
            @session.unsupported(opening.span, "When implicit receiver calls do not admit shorthand-block arguments")
          end
          if arguments.any? { |argument| @session.node_for(argument).kind.named_argument? }
            @session.unsupported(name.span, "When implicit receiver named arguments require a source-indexed receiver span")
          end
          return @session.append(
            SyntaxNodeKind::Call,
            @session.source_span(dot.span.start_byte, closing.span.end_byte),
            name: name.value,
            children: [marker] + arguments,
            call_form: CallForm::ReceiverParenthesized,
            name_span: name.span
          )
        end
      end

      @session.append(
        SyntaxNodeKind::Call,
        @session.source_span(dot.span.start_byte, name.span.end_byte),
        name: name.value,
        children: [marker],
        call_form: CallForm::Receiver,
        name_span: name.span
      )
    end

    private def parse_ternary_arm(context : StatementContext, expression_parse_context : ExpressionParseContext) : NodeRef
      arm_context = expression_parse_context.for_ternary_arm
      @session.with_empty_typed_hash_preflight do
        @session.with_ternary_delimiters do
          value = @range_expressions.parse(context, arm_context) { parse_or(context, arm_context) }
          if question = @session.current_token
            if question.kind.question?
              condition = materialize_expression_value(value, arm_context)
              @transfer_entry_guard.reject_direct_transfer_expression!(condition, "ternary condition")
              value = ExpressionValue.node(@ternary_parser.parse_after_condition(
                condition,
                -> { parse_ternary_arm(context, arm_context) },
                reject_unspaced_symbol_fallback: true
              ))
            end
          end
          if value.assignment_target
            operator = @session.current_token
            @session.reject(
              operator ? operator.span : value.span(@session),
              ParseIssueCode::InvalidAssignmentTarget,
              "assignment cannot be an ungrouped ternary arm"
            )
          end
          materialize_expression_value(value, arm_context)
        end
      end
    end

    def parse_proc_literal_atom(
      token : ParseToken,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : NodeRef
      @proc_literals.parse(token, context, expression_parse_context.statement_continuation_or(@statement_continuation))
    end

    private def parse_super_call(
      token : ParseToken,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      if parenthesized_call_ahead?
        parse_direct_call(token, context, expression_parse_context)
      elsif command_arguments_ahead?(
              token,
              respect_binding: false,
              allow_signed_argument: !expression_parse_context.macro_names?
            )
        parse_command_call(token, context, expression_parse_context)
      elsif expression_parse_context.macro_names?
        @session.consume_item
        parse_name(token, expression_parse_context)
      else
        @session.consume_item
        @session.append(
          SyntaxNodeKind::Call,
          token.span,
          name: token.value,
          call_form: CallForm::Implicit,
          name_span: token.span
        )
      end
    end

    private def parse_macro_statement(
      context : StatementContext,
      slot : StatementSlot,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      parse_statement(
        context,
        @statement_continuation,
        statement_slot: slot,
        expression_parse_context: expression_parse_context
      )
    end

    def parse_statement(
      context : StatementContext,
      statements : StatementContinuation,
      allow_specialized_assignments : Bool = true,
      allow_call_block : Bool = true,
      allow_instance_variable_assignments : Bool = false,
      allow_class_variable_op_assignments : Bool? = nil,
      root_local_assignment_rhs : PlainAssignmentRhs? = nil,
      instance_variable_assignment_rhs : PlainAssignmentRhs? = nil,
      statement_slot : StatementSlot? = nil,
      call_block_body_context : StatementContext? = nil,
      expression_parse_context : ExpressionParseContext? = nil,
    ) : NodeRef
      class_variable_op_assignments = if allow_class_variable_op_assignments.nil?
                                        allow_specialized_assignments
                                      else
                                        allow_class_variable_op_assignments.not_nil!
                                      end
      expression_start = @session.expression_start_token(context)
      if target = expression_start
        if class_variable_op_assignments && target.kind.class_variable? && (operator = class_variable_compound_assignment_ahead?(target))
          return parse_class_variable_op_assignment(target, operator, context)
        end
      end
      not_operand_finisher : NotOperandFinisher? = nil
      body_context = call_block_body_context || (context.method_body? ? context : nil)
      base_expression_context = expression_parse_context || ExpressionParseContext.new
      body_statements = base_expression_context.statement_continuation_or(statements)
      if token = expression_start
        if token.kind.bang?
          not_operand_finisher = ->(operand : NodeRef, attachment_context : ExpressionParseContext) do
            attach_call_block(
              operand,
              attachment_context.statement_continuation_or(statements),
              allow_call_block,
              body_context
            )
          end
        end
      end
      expression_parse_context = call_block_expression_context(
        base_expression_context,
        statements,
        allow_call_block,
        body_context
      )
      expression = parse(
        context,
        not_operand_finisher,
        statement_slot,
        root_local_assignment_rhs,
        allow_instance_variable_assignments ? instance_variable_assignment_rhs : nil,
        expression_parse_context
      )
      return expression unless body_context

      if root_assignment_skips_call_block?(expression, expression_start, root_local_assignment_rhs,
           allow_instance_variable_assignments ? instance_variable_assignment_rhs : nil)
        return expression
      end

      attach_call_block(expression, body_statements, allow_call_block, body_context)
    end

    private def root_assignment_skips_call_block?(
      expression : NodeRef,
      root_token : ParseToken?,
      root_local_assignment_rhs : PlainAssignmentRhs?,
      instance_variable_assignment_rhs : PlainAssignmentRhs?,
    ) : Bool
      return false unless root_token
      node = @session.node_for(expression)
      return false unless node.kind.assign?
      target_ref = node.children.first?
      return false unless target_ref
      target = @session.node_for(target_ref)
      return false unless target.span.start_byte == root_token.span.start_byte
      (root_local_assignment_rhs != nil && target.kind.var?) ||
        (instance_variable_assignment_rhs != nil && target.kind.instance_variable?)
    end

    private def call_block_expression_context(
      base_expression_context : ExpressionParseContext,
      statements : StatementContinuation,
      allow_call_block : Bool,
      body_context : StatementContext?,
    ) : ExpressionParseContext
      return base_expression_context unless body_context

      base_expression_context.with_call_block_attachment(
        ->(node : NodeRef, attachment_context : ExpressionParseContext) do
          attach_call_block(
            node,
            attachment_context.statement_continuation_or(statements),
            allow_call_block,
            body_context
          )
        end
      )
    end

    private def value_call_block_body_context(context : StatementContext) : StatementContext
      if context.method_body? || context.function_body?
        context
      else
        StatementContext::ControlBody
      end
    end

    # Conditions are expression slots, not statement slots. Callers may supply
    # an ordinary local-assignment RHS without granting statement-slot authority.
    def parse_condition_with_call_block(
      context : StatementContext,
      statements : StatementContinuation,
      allow_call_block : Bool,
      call_block_body_context : StatementContext? = nil,
      enclosing_expression_context : ExpressionParseContext? = nil,
      root_local_assignment_rhs : PlainAssignmentRhs? = nil,
      postfix_condition : Bool = true,
    ) : NodeRef
      @session.with_brace_call_block_tokens do
        not_operand_finisher : NotOperandFinisher? = nil
        body_context = call_block_body_context || (context.method_body? ? context : nil)
        base_expression_context = enclosing_expression_context || ExpressionParseContext.new
        body_statements = base_expression_context.statement_continuation_or(statements)
        @session.refuse_line_break_before_condition!(@session.current_item)
        if token = @session.current_token
          if token.kind.bang?
            not_operand_finisher = ->(operand : NodeRef, attachment_context : ExpressionParseContext) do
              attach_call_block(
                operand,
                attachment_context.statement_continuation_or(statements),
                allow_call_block,
                body_context
              )
            end
          end
        end
        expression_parse_context = call_block_expression_context(
          base_expression_context,
          statements,
          allow_call_block,
          body_context
        )
        @transfer_entry_guard.reject_leading_transfer!(context, "condition")
        expression = parse(
          context,
          not_operand_finisher,
          root_local_assignment_rhs: root_local_assignment_rhs,
          expression_parse_context: expression_parse_context
        )
        attach_call_block(expression, body_statements, allow_call_block, body_context)
      end
    end

    private def parse_value_required(
      context : StatementContext,
      role : String,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : NodeRef
      @transfer_entry_guard.reject_leading_transfer!(context, role)
      parse(context, expression_parse_context: expression_parse_context)
    end

    private def attach_call_block(
      expression : NodeRef,
      statements : StatementContinuation,
      allow_call_block : Bool,
      body_context : StatementContext? = nil,
    ) : NodeRef
      @session.skip_horizontal_and_comments
      # Call-block probing must leave context-dependent suffixes (for example
      # the scanner's provisional `//`) for their owning expression tier.
      # Demanding current_token here would reject that suffix before the
      # arithmetic parser can classify it.
      opening = @session.raw_item_at(0).as?(ParseToken)
      return expression unless opening && opening.kind.keyword? && opening.value == "do"
      call = @session.node_for(expression)
      if call.kind.call? && call.children.any? { |ref| @session.node_for(ref).kind.block_argument? }
        @session.unsupported(opening.span, "an explicit block argument cannot also own an attached call block")
      end
      if call.kind.call? && call.children.any? { |ref| @session.node_for(ref).kind.shorthand_block? }
        @session.unsupported(opening.span, "a Call cannot own both receiver shorthand and an attached call block")
      end
      @session.unsupported(opening.span, "call blocks are outside this expression slot") unless allow_call_block
      unless @session.receiver_call?(expression) || @session.implicit_call_without_arguments?(expression) ||
             command_call_with_arguments?(expression) || receiver_command_call_with_arguments?(expression) ||
             parenthesized_direct_call_without_block_children?(expression)
        @session.unsupported(opening.span, "do block requires a receiver call, a childless implicit call, an ordinary command call, or a parenthesized direct call")
      end

      selected_body_context = body_context || @session.unsupported(opening.span, "call-block statement context is unavailable")
      parse_call_block(expression, opening, statements, selected_body_context)
    end

    private def parenthesized_direct_call_without_block_children?(expression : NodeRef) : Bool
      call = @session.node_for(expression)
      call.kind.call? && call.call_form == CallForm::ParenthesizedDirect &&
        call.children.none? do |argument_ref|
          @session.node_for(argument_ref).kind.in?(SyntaxNodeKind::ShorthandBlock,
            SyntaxNodeKind::BlockArgument, SyntaxNodeKind::Block)
        end
    end

    # Shared by method/member grammar for syntax-only constant paths.
    def parse_path(
      description : String,
      stop_at_nominal_compound_assignment : Bool = false,
      yield_before_multiplicative : Bool = false,
    ) : NodeRef
      @paths.parse(description, stop_at_nominal_compound_assignment, yield_before_multiplicative)
    end

    private def parse_annotation_arguments(
      opening : ParseToken,
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : Tuple(Array(NodeRef), ParseToken, Bool)
      parse_arguments(
        opening,
        context,
        expression_parse_context: expression_context,
        allow_annotation_whitespace_separators: true,
        allow_call_argument_splat: false
      )
    end

    def parse_type(
      description : String,
      context : StatementContext? = nil,
      expression_parse_context : ExpressionParseContext? = nil,
      *,
      allow_trailing_proc_arrow : Bool = false,
      root_c_export : Bool = false,
    ) : NodeRef
      @types.parse(
        description,
        context || @statement_context,
        expression_parse_context || @active_expression_parse_context || ExpressionParseContext.new,
        allow_trailing_proc_arrow: allow_trailing_proc_arrow,
        root_c_export: root_c_export
      )
    end

    def parse_adamas_definition_input : NodeRef
      @types.parse_adamas_input(
        "method parameter",
        StatementContext::MethodBody,
        @active_expression_parse_context || ExpressionParseContext.new
      )
    end

    # Type aliases share the recursive type parser and its measured arrow
    # Proc production regardless of whether the declaration is at the root,
    # in a nominal body, or in a LibBody.
    def parse_type_alias_rhs(
      description : String,
      context : StatementContext? = nil,
      expression_parse_context : ExpressionParseContext? = nil,
    ) : NodeRef
      @types.parse_type_alias_rhs(
        description,
        context || @statement_context,
        expression_parse_context || @active_expression_parse_context || ExpressionParseContext.new
      )
    end

    # FFI declarations and C aggregate fields share the ordinary type parser
    # while enabling arrow Proc syntax only in selected type slots.
    def parse_lib_function_type(
      description : String,
      allow_bare_proc : Bool,
      allow_grouped_proc : Bool,
      comma_boundary : Proc(Bool),
      context : StatementContext,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
      allow_parenthesized_proc_inputs : Bool = false,
    ) : NodeRef
      @types.parse_lib_function_type(
        description,
        allow_bare_proc,
        allow_grouped_proc,
        comma_boundary,
        context,
        expression_parse_context,
        allow_parenthesized_proc_inputs
      )
    end

    def parse_path_or_generic_target(
      description : String,
      context : StatementContext? = nil,
      expression_parse_context : ExpressionParseContext? = nil,
    ) : NodeRef
      @types.parse_path_or_generic_target(
        description,
        context || @statement_context,
        expression_parse_context || @active_expression_parse_context || ExpressionParseContext.new
      )
    end

    # Property arguments use the same parse-time local binding classification
    # as ordinary bare names without widening expression-call dispatch.
    def parse_nominal_property_name(token : ParseToken) : NodeRef
      parse_name(token)
    end

    def compound_assignment_operator_after(target : ParseToken) : ParseToken?
      @op_assignments.operator_after_target(target)
    end

    def parse_class_variable_op_assignment(target : ParseToken, operator : ParseToken, context : StatementContext) : NodeRef
      unless context.method_body? || context.nominal_body?
        @session.unsupported(operator.span, "ClassVariable OpAssign is outside an admitted direct owner")
      end

      validated_class_variable_name(target)
      current = @session.current_token
      unless current && current.same_occurrence?(target)
        @session.reject(target.span, ParseIssueCode::InvalidAssignmentTarget, "ClassVariable OpAssign target is not at the current source position")
      end
      @session.consume_item
      @op_assignments.parse(
        PlainAssignmentTarget.class_variable(target, prefix_consumed: true),
        operator,
        context,
        ->(rhs_context : StatementContext) { parse(rhs_context) }
      )
    end

    private def parse_or(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
    ) : ExpressionValue
      expression = parse_and(context, expression_parse_context, not_operand_finisher)
      while operator = @session.current_token
        break unless operator.kind.or? || logical_word_operator?(operator, "or")
        @session.consume_item
        skip_logical_continuation_trivia!(context)
        ensure_logical_operand_after!(operator, context)
        left = materialize_expression_value(expression, expression_parse_context)
        @transfer_entry_guard.reject_direct_transfer_expression!(left, "logical receiver")
        right = materialize_expression_value(parse_and(context, expression_parse_context), expression_parse_context)
        left_span = @session.span_for(left)
        right_span = @session.span_for(right)
        expression = ExpressionValue.node(@session.append(
          SyntaxNodeKind::Or,
          @session.source_span(left_span.start_byte, right_span.end_byte),
          children: [left, right]
        ))
      end
      expression
    end

    private def parse_and(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
    ) : ExpressionValue
      expression = parse_membership(context, expression_parse_context, not_operand_finisher)
      while operator = @session.current_token
        break unless operator.kind.and? || logical_word_operator?(operator, "and")
        @session.consume_item
        skip_logical_continuation_trivia!(context)
        ensure_logical_operand_after!(operator, context)
        left = materialize_expression_value(expression, expression_parse_context)
        @transfer_entry_guard.reject_direct_transfer_expression!(left, "logical receiver")
        right = materialize_expression_value(parse_membership(context, expression_parse_context), expression_parse_context)
        left_span = @session.span_for(left)
        right_span = @session.span_for(right)
        expression = ExpressionValue.node(@session.append(
          SyntaxNodeKind::And,
          @session.source_span(left_span.start_byte, right_span.end_byte),
          children: [left, right]
        ))
      end
      expression
    end

    private def logical_word_operator?(token : ParseToken, spelling : String? = nil) : Bool
      return false unless @session.language_profile.experimental_adamas? && token.kind.identifier?

      word_matches = spelling ? token.value == spelling : token.value.in?("and", "or")
      word_matches && LogicalWordGrammar.separated?(@session.revision, token.span.start_byte, token.span.end_byte)
    end

    private def parse_membership(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
    ) : ExpressionValue
      expression = parse_relational(context, expression_parse_context, not_operand_finisher)
      return expression unless @session.scalar_membership_enabled?
      operator = @session.current_token
      return expression unless operator
      negated_tail = negated_membership_tail(operator)
      return expression unless negated_tail || membership_marker?(operator)

      left = materialize_expression_value(expression, expression_parse_context)
      @transfer_entry_guard.reject_direct_transfer_expression!(left, "membership operand")
      @session.consume_item if negated_tail
      @session.consume_item
      item = @session.expression_start_item(context)
      unless item.is_a?(ParseToken) && item.kind.in?(LexTokenKind::LeftParen, LexTokenKind::LeftBracket)
        @session.unsupported(item.try(&.span) || @session.eof_span, "membership requires a parenthesized half-open range or a literal list")
      end

      right = parse_atom(context, expression_parse_context)
      right_span = @session.span_for(right)
      unless MembershipSyntax.constants(@session.node_for(right)) { |ref| @session.node_for(ref) }
        @session.unsupported(right_span, "membership requires two signed Int32 bounds or a nonempty list of signed Int32 literals")
      end
      if following = @session.current_token
        tail = negated_membership_tail(following)
        if tail || membership_marker?(following)
          span = @session.source_span(following.span.start_byte, (tail || following).span.end_byte)
          @session.unsupported(span, "membership relations cannot be chained")
        end
      end

      ExpressionValue.node(@session.append(
        SyntaxNodeKind::Membership,
        @session.source_span(@session.span_for(left).start_byte, right_span.end_byte),
        value: negated_tail ? MembershipSyntax::NEGATED : nil,
        children: [left, right]
      ))
    end

    private def membership_marker?(token : ParseToken) : Bool
      token.kind.keyword? && token.value == "in"
    end

    private def negated_membership_tail(marker : ParseToken, offset : Int32 = 0) : ParseToken?
      return unless @session.scalar_membership_enabled? && marker.kind.identifier? && marker.value == "not"
      start_byte = marker.span.start_byte
      return unless start_byte > 0 && @session.revision.byte_at(start_byte - 1).in?(0x20_u8, 0x09_u8)

      gap = @session.raw_item_at(offset + 1).as?(ParseTrivia)
      return unless gap && gap.kind.horizontal_space?
      tail = @session.raw_item_at(offset + 2).as?(ParseToken)
      tail if tail && membership_marker?(tail)
    end

    private def skip_logical_continuation_trivia!(context : StatementContext) : Nil
      while item = @session.expression_start_item(context)
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.consume_item
      end
    end

    private def ensure_logical_operand_after!(operator : ParseToken, context : StatementContext) : Nil
      if item = @session.expression_start_item(context)
        if item.is_a?(ParseTrivia) && item.kind.newline?
          @session.reject(item.span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
        end
        if token = item.as?(ParseToken)
          if token.kind.keyword? && token.value.in?("end", "else", "elsif", "rescue", "ensure")
            @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
          end
          if token.kind.in?(LexTokenKind::Comma, LexTokenKind::RightParen, LexTokenKind::Semicolon,
               LexTokenKind::Or, LexTokenKind::And, LexTokenKind::Pipe, LexTokenKind::BitwiseXor,
               LexTokenKind::BitwiseAnd, LexTokenKind::WrappingPlus, LexTokenKind::WrappingMinus,
               LexTokenKind::WrappingStar, LexTokenKind::ShiftLeft, LexTokenKind::ShiftRight,
               LexTokenKind::EqualEqual, LexTokenKind::NotEqual, LexTokenKind::TripleEqual, LexTokenKind::Less,
               LexTokenKind::LessEqual, LexTokenKind::Greater, LexTokenKind::GreaterEqual)
            @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
          end
        end
      else
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
      end
    end

    private def parse_relational(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
    ) : ExpressionValue
      expression = parse_equality(context, expression_parse_context, not_operand_finisher)
      while operator = @session.current_token
        break unless operator.kind.in?(LexTokenKind::Less, LexTokenKind::LessEqual, LexTokenKind::Greater, LexTokenKind::GreaterEqual)
        @session.consume_item
        skip_binary_continuation_trivia!(context)
        left = materialize_expression_value(expression, expression_parse_context)
        @transfer_entry_guard.reject_direct_transfer_expression!(left, "operator receiver")
        ensure_operand_after!(operator, context)
        right = materialize_expression_value(parse_equality(context, expression_parse_context), expression_parse_context)
        expression = ExpressionValue.node(append_operator_call(operator, left, right))
      end
      expression
    end

    private def parse_equality(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
    ) : ExpressionValue
      expression = parse_bitwise_or_xor(context, expression_parse_context, not_operand_finisher)
      while operator = @session.current_token
        break unless operator.kind.in?(LexTokenKind::EqualEqual, LexTokenKind::NotEqual, LexTokenKind::TripleEqual)
        @session.consume_item
        skip_binary_continuation_trivia!(context)
        left = materialize_expression_value(expression, expression_parse_context)
        @transfer_entry_guard.reject_direct_transfer_expression!(left, "operator receiver")
        ensure_operand_after!(operator, context)
        right = materialize_expression_value(parse_bitwise_or_xor(context, expression_parse_context), expression_parse_context)
        expression = ExpressionValue.node(append_operator_call(operator, left, right))
      end
      expression
    end

    private def parse_bitwise_or_xor(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
    ) : ExpressionValue
      expression = parse_bitwise_and(context, expression_parse_context, not_operand_finisher)
      while operator = @session.current_token
        break unless operator.kind.in?(LexTokenKind::Pipe, LexTokenKind::BitwiseXor)
        @session.consume_item
        skip_binary_continuation_trivia!(context)
        ensure_operand_after!(operator, context)
        left = materialize_expression_value(expression, expression_parse_context)
        @transfer_entry_guard.reject_direct_transfer_expression!(left, "operator receiver")
        right = materialize_expression_value(parse_bitwise_and(context, expression_parse_context), expression_parse_context)
        expression = ExpressionValue.node(append_operator_call(operator, left, right))
      end
      expression
    end

    private def parse_bitwise_and(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
    ) : ExpressionValue
      expression = parse_shift_left(context, expression_parse_context, not_operand_finisher)
      while operator = @session.current_token
        break unless operator.kind.bitwise_and?
        @session.consume_item
        skip_binary_continuation_trivia!(context)
        left = materialize_expression_value(expression, expression_parse_context)
        @transfer_entry_guard.reject_direct_transfer_expression!(left, "operator receiver")
        ensure_operand_after!(operator, context)
        right = materialize_expression_value(parse_shift_left(context, expression_parse_context), expression_parse_context)
        expression = ExpressionValue.node(append_operator_call(operator, left, right))
      end
      expression
    end

    private def parse_shift_left(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      not_operand_finisher : NotOperandFinisher? = nil,
    ) : ExpressionValue
      expression = @arithmetic.parse(context, expression_parse_context, not_operand_finisher)
      while operator = @session.current_token
        break unless operator.kind.in?(LexTokenKind::ShiftLeft, LexTokenKind::ShiftRight)
        @session.consume_item
        skip_binary_continuation_trivia!(context)
        left = materialize_expression_value(expression, expression_parse_context)
        @transfer_entry_guard.reject_direct_transfer_expression!(left, "operator receiver")
        ensure_operand_after!(operator, context)
        right = materialize_expression_value(@arithmetic.parse(context, expression_parse_context), expression_parse_context)
        expression = ExpressionValue.node(append_operator_call(operator, left, right))
      end
      expression
    end

    private def skip_binary_continuation_trivia!(context : StatementContext) : Nil
      while item = @session.expression_start_item(context)
        break unless item.is_a?(ParseTrivia) &&
                     item.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment)
        @session.consume_item
      end
    end

    private def parse_atom_with_postfix(context : StatementContext, expression_parse_context : ExpressionParseContext) : ExpressionValue
      if target = @session.expression_start_token(context)
        if expression_parse_context.macro_names? && target.kind.instance_variable? && target.value == "@type"
          @session.unsupported(target.span, "actual @type inside a macro expression requires unrepresented macro-definition state")
        end
      end
      if target = pending_assignment_target(context)
        return target
      end

      expression = @session.with_scan_decision(LexScanDecision::EmptyTypedHash) do
        parse_symbol_literal_atom(context) || parse_atom(context, expression_parse_context)
      end
      if node = @session.node_for(expression)
        if node.kind.control_transfer?
          if suffix = @session.current_token
            if suffix.kind.in?(LexTokenKind::Dot, LexTokenKind::LeftBracket, LexTokenKind::LeftParen)
              @session.reject(
                node.span,
                ParseIssueCode::UnexpectedToken,
                "Control transfer cannot be used as a receiver"
              )
            end
          end
        end
      end
      value = ExpressionValue.node(expression)
      loop do
        value = @session.with_scan_decision(LexScanDecision::IndexRead) do
          parse_receiver_postfix_value(value, context, expression_parse_context)
        end
        expression = value.node_ref
        break unless expression
        cursor_before_attachment = @session.committed_cursor_position
        # In `f g 1 do … end` the block belongs to `g`, while in
        # `f r.g 1 do … end` and `f g(1) do … end` it belongs to `f`.
        attachment_context = if command_call_with_arguments?(expression)
                               expression_parse_context.fresh_expression_boundary
                             else
                               expression_parse_context
                             end
        attached = attachment_context.attach_call_block(expression)
        break if attached == expression

        value = ExpressionValue.node(attached)
        cursor_after_attachment = @session.committed_cursor_position
        # The shared attachment parser publishes only complete source-owned
        # do/end blocks. Resume postfix parsing only when that attachment also
        # consumed source, so a malformed or non-progressing adapter cannot
        # create a loop.
        break unless cursor_after_attachment > cursor_before_attachment
      end
      value
    end

    # Symbol scanning is enabled only while classifying this primary atom.
    # Restore the cursor context before the ordinary atom parser can descend
    # into arguments, parenthesized expressions, or type-sensitive postfixes.
    private def parse_symbol_literal_atom(context : StatementContext) : NodeRef?
      @session.with_symbol_literals do
        if token = @session.expression_start_item(context).as?(ParseToken)
          if token.kind.symbol_literal?
            @session.consume_item
            @session.append(SyntaxNodeKind::SymbolLiteral, token.span, value: token.value)
          end
        end
      end
    end

    private def parse_atom(context : StatementContext, expression_parse_context : ExpressionParseContext) : NodeRef
      # Classify and consume a possible regex opener before any default-mode
      # lookup can demand its provisional unsupported slash event.
      if opening = consume_regex_literal_open
        return @regex_literals.parse(opening, context, expression_parse_context)
      end

      @session.skip_horizontal_and_comments
      item = @session.current_item
      if item.is_a?(ParseStringOpen)
        return @string_interpolations.parse(context, expression_parse_context)
      end
      unless token = item.as?(ParseToken)
        if item
          if item.is_a?(ParseTrivia) && item.kind.newline?
            @session.reject(item.span, ParseIssueCode::ExpectedExpression, "expected an expression before newline")
          end
          @session.unsupported(item.span, "method expression form is outside the SourceSpan slice")
        end
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an expression")
      end

      case token.kind
      when .annotation_open?
        @annotations.parse_application(token, context, expression_parse_context)
      when .macro_control_open?, .macro_output_open?
        @macro_expressions.parse(token, context, expression_parse_context)
      when .proc_arrow?
        parse_proc_literal_atom(token, context, expression_parse_context)
      when .char_literal?
        @session.consume_item
        @session.append(SyntaxNodeKind::CharLiteral, token.span, value: token.value)
      when .integer_literal?
        @session.consume_item
        parse_integer(token)
      when .float_literal?
        @session.consume_item
        parse_float(token)
      when .string_literal?
        @session.consume_item
        @session.append(SyntaxNodeKind::StringLiteral, token.span, value: token.value)
      when .instance_variable?
        if expression_parse_context.macro_names? && token.value == "@type"
          @session.unsupported(token.span, "actual @type inside a macro expression requires unrepresented macro-definition state")
        end
        @session.consume_item
        @session.append(SyntaxNodeKind::InstanceVariable, token.span, name: token.value)
      when .class_variable?
        name = validated_class_variable_name(token)
        if operator = class_variable_compound_assignment_ahead?(token)
          @session.unsupported(operator.span, "ClassVariable OpAssign is only admitted at a method statement or local-assignment RHS entry")
        end
        @session.consume_item
        @session.append(SyntaxNodeKind::ClassVariable, token.span, name: name)
      when .special_variable?
        @session.consume_item
        @session.append(SyntaxNodeKind::SpecialVariable, token.span, name: token.value)
      when .constant?, .double_colon?
        if token.kind.double_colon?
          if following = absolute_root_method_name_ahead?
            # Absolute-root method calls are valid Crystal syntax, but the
            # current Call representation does not retain their global owner.
            # Keep them distinct from malformed paths and absolute constants.
            @session.unsupported(following.span, "absolute-root method calls are outside the expression slice")
          end
        end
        path = parse_path("expression", yield_before_multiplicative: true)
        head = if @session.language_profile.experimental_adamas? &&
                  (opening = @session.current_token) && opening.kind.left_paren? &&
                  @session.span_for(path).end_byte == opening.span.start_byte &&
                  @session.declared_enum?(@session.node_for(path))
                 parse_variant_application(path, opening, context)
               else
                 @generic_applications.after_path(path, context, expression_parse_context)
               end
        parse_custom_collection_literal_after(head, context, expression_parse_context)
      when .identifier?, .underscore?
        if @session.contextual_match_ahead?(token)
          if control_expression = @scalar_control_expression
            if expression = control_expression.call(token, context, nil, expression_parse_context)
              return expression
            end
          end
        end
        parse_name_atom(token, context, expression_parse_context)
      when .left_paren?
        parse_parenthesized(token, context, expression_parse_context)
      when .left_brace?
        next_item = @session.peek_after_ignored(1)
        if next_token = next_item.as?(ParseToken)
          if next_token.kind.right_brace?
            @empty_typed_hashes.parse(token)
          else
            @brace_literals.parse(token, context, expression_parse_context)
          end
        else
          @brace_literals.parse(token, context, expression_parse_context)
        end
      when .left_bracket?
        if token.span.end_byte < @session.revision.byte_size && @session.revision.byte_at(token.span.end_byte) == ']'.ord.to_u8
          @empty_typed_arrays.parse(token)
        else
          @nonempty_arrays.parse(token, context, expression_parse_context)
        end
      when .keyword?
        case token.value
        when "super"
          parse_super_call(token, context, expression_parse_context)
        when "annotation"
          @annotations.parse_definition(token)
        when "typeof"
          @type_of.parse(token, context, expression_parse_context)
        when "begin"
          @begin_rescue_parser.parse(
            token,
            context,
            expression_parse_context.statement_continuation_or(@statement_continuation),
          )
        when "yield"
          @yield_expressions.parse(token, context, expression_parse_context)
        when "true", "false"
          @session.consume_item
          @session.append(SyntaxNodeKind::BoolLiteral, token.span, value: token.value)
        when "self"
          @session.consume_item
          if opening = token_after_gap.try { |following| following if following.kind.left_brace? }
            @session.unsupported(opening.span, "a brace block after self is outside the expression slice")
          end
          @session.append(SyntaxNodeKind::Var, token.span, name: token.value)
        when "nil"
          @session.consume_item
          @session.append(SyntaxNodeKind::NilLiteral, token.span)
        when "pointerof"
          @pointer_of.parse(token, context) do |operand_context|
            parse(operand_context, expression_parse_context: expression_parse_context.fresh_expression_boundary)
          end
        when "return", "break", "next"
          if @session.keyword_colon_space_follows?(token) && !expression_parse_context.ternary_arm?
            parse_name_atom(token, context, expression_parse_context)
          else
            @common_transfers.parse(
              token,
              context,
              stop_before_ternary_separator: expression_parse_context.ternary_arm?,
            ) do |payload_context|
              parse_value_required(payload_context, "transfer payload", expression_parse_context.fresh_expression_boundary)
            end
          end
        else
          if token.value.in?("if", "unless", "while", "until", "case")
            if control_expression = @scalar_control_expression
              statement_slot = if @prefix_statement_start_byte == token.span.start_byte
                                 @prefix_statement_slot
                               else
                                 nil
                               end
              if token.value.in?("if", "unless") && @prefix_statement_start_byte == token.span.start_byte
                # Consume the root-only slot before recursive parsing begins.
                @prefix_statement_slot = nil
                @prefix_statement_start_byte = nil
              end
              if expression = control_expression.call(token, context, statement_slot, expression_parse_context)
                return expression
              end
            end
          end
          if expression_parse_context.macro_names? && token.value == "nil?"
            parse_name_atom(token, context, expression_parse_context)
          elsif ContextualNameGrammar.ordinary_local_keyword?(token.kind, token.value)
            parse_name_atom(token, context, expression_parse_context)
          else
            @session.unsupported(token.span, "keyword expression is outside the method expression slice")
          end
        end
      when .and?
        @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected an expression before &&")
      when .right_paren?
        @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected an expression before ')'")
      when .assign?
        @session.reject(token.span, ParseIssueCode::InvalidAssignmentTarget, "assignment operator requires an eligible target")
      when .plus_assign?, .minus_assign?, .star_assign?
        @session.reject(token.span, ParseIssueCode::InvalidAssignmentTarget, "compound assignment operator requires an eligible target")
      when .compound_assignment?
        if token.value == "/="
          @session.unsupported(token.span, "slash-equals at expression start is outside the parser slice")
        else
          @session.reject(token.span, ParseIssueCode::InvalidAssignmentTarget, "compound assignment operator requires an eligible target")
        end
      else
        @session.unsupported(token.span, "method expression token is outside the SourceSpan slice")
      end
    end

    # A slash is a regex opener only at an expression operand boundary. Consume
    # it while the overlay is active so later interpolation code and postfix
    # parsing resume the ordinary slash decision.
    private def consume_regex_literal_open : ParseRegexOpen?
      @session.with_regex_operand do
        item = @session.current_item
        if item.is_a?(ParseRegexOpen)
          @session.consume_item.as(ParseRegexOpen)
        end
      end
    end

    private def regex_literal_open_ahead? : Bool
      @session.with_regex_operand do
        item = @session.current_item
        item.is_a?(ParseRegexOpen)
      end
    end

    private def absolute_root_method_name_ahead? : ParseToken?
      offset = 1
      while item = @session.raw_item_at(offset)
        if trivia = item.as?(ParseTrivia)
          unless trivia.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment)
            return nil
          end
          offset += 1
          next
        end

        following = item.as?(ParseToken)
        return following if following && following.kind.in?(LexTokenKind::Identifier, LexTokenKind::Keyword)
        return nil
      end
      nil
    end

    private def parse_custom_collection_literal_after(
      head : NodeRef,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      head_node = @session.node_for(head)
      return head unless head_node.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType)

      opening = @session.peek_after_ignored(0).as?(ParseToken)
      return head unless opening && opening.kind.left_brace?

      return head unless @types.horizontal_gap_fills?(head_node.span.end_byte, opening.span.start_byte)

      body = @brace_literals.parse(opening, context, expression_parse_context, type_headed_collection: true)
      body_node = @session.node_for(body)
      unless body_node.kind.in?(SyntaxNodeKind::TupleLiteral, SyntaxNodeKind::NonemptyHashLiteral)
        @session.unsupported(body_node.span, "custom collection body is outside the shared tuple/hash grammar")
      end

      if suffix = @session.peek_after_ignored(0).as?(ParseToken)
        if suffix.kind.keyword? && suffix.value == "of" &&
           @types.horizontal_gap_fills?(body_node.span.end_byte, suffix.span.start_byte)
          @session.reject(suffix.span, ParseIssueCode::UnexpectedToken, "type-headed collection literals do not take an 'of' suffix")
        end
      end

      @session.append(
        SyntaxNodeKind::CustomCollectionLiteral,
        @session.source_span(head_node.span.start_byte, body_node.span.end_byte),
        children: [head, body]
      )
    end

    private def parse_receiver_postfix(
      initial : NodeRef,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : NodeRef
      materialize_expression_value(parse_receiver_postfix_value(ExpressionValue.node(initial), context, expression_parse_context), expression_parse_context)
    end

    private def parse_receiver_shorthand_body(
      receiver : NodeRef,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      body_context = expression_parse_context.fresh_expression_boundary
      body = parse_receiver_postfix(receiver, context, body_context)
      body_context.attach_call_block(body)
    end

    private def parse_receiver_postfix_value(
      initial : ExpressionValue,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : ExpressionValue
      expression = initial
      loop do
        if @session.multiplicative_operator_candidate_after?(
             expression.span(@session).end_byte,
             expression.materialized_ref
           ) do
             materialize_expression_value(expression, expression_parse_context)
           end
          return expression
        end
        consume_receiver_postfix_line_break_before_dot!(expression)

        expression_ref = expression.materialized_ref
        unless expression_ref
          # A pending assignment target has no postfix owner. If a postfix
          # token does appear, first publish it as the ordinary read value;
          # the exact '=' check below keeps an indexed target unpublished.
          target = expression.assignment_target
          if target && target.kind.index?
            if assignment = @session.current_token
              if assignment.kind.assign?
                return expression
              end
            end
          end
          expression_ref = materialize_expression_value(expression, expression_parse_context)
        end

        if @session.language_profile.experimental_adamas? && !expression_parse_context.macro_names? &&
           (marker = @session.current_token) && marker.kind.question?
          operand = @session.node_for(expression_ref)
          if marker.span.start_byte == operand.span.end_byte && AdamasFailureSyntax.propagating_receiver?(@session.revision, operand) &&
             (dot = @session.raw_item_at(1).as?(ParseToken)) && dot.kind.dot?
            @session.consume_item
            expression_ref = @session.append(SyntaxNodeKind::TryPropagation,
              @session.source_span(operand.span.start_byte, marker.span.end_byte), children: [expression_ref])
            expression = ExpressionValue.node(expression_ref)
          end
        end

        reject_empty_typed_hash_postfix!(expression_ref)
        reject_typed_array_postfix!(expression_ref)
        if opening = @session.current_token
          if opening.kind.left_bracket? && @session.contains_receiver_shorthand_marker?(expression_ref) &&
             !receiver_shorthand_marker_on_receiver_spine?(expression_ref)
            @session.unsupported(opening.span, "index reads on receiver shorthand expressions are outside the method expression slice")
          end
        end
        access = parse_index_access_after(expression_ref, context, expression_parse_context)
        if access
          value = index_access_value(expression_ref, access)
          return value if value.assignment_target
          expression = value
          next
        end

        unless expression_parse_context.macro_names?
          if predicate = @nil_predicates.parse_after(expression_ref, @session.number_literal?(expression_ref))
            expression = ExpressionValue.node(predicate)
            next
          end
        end

        if cast = @casts.parse_after(expression_ref)
          expression = ExpressionValue.node(cast)
          next
        end

        if opening = @session.current_token
          if opening.kind.left_brace?
            unless valid_brace_call_callee?(expression_ref)
              node = @session.node_for(expression_ref)
              if expression_parse_context.defer_noncall_brace_to_enclosing_call? &&
                 !node.kind.call? && !node.kind.call_with_block? && !node.kind.path?
                return expression
              end
              @session.unsupported(opening.span, "brace CallWithBlock requires an admitted call callee")
            end

            call_span = @session.span_for(expression_ref)
            layout = SyntaxSourceLayout.new(@session.revision)
            unless layout.skip_horizontal_only(call_span.end_byte, opening.span.start_byte) == opening.span.start_byte
              @session.unsupported(opening.span, "brace CallWithBlock must follow its callee on the same line")
            end

            expression = ExpressionValue.node(@brace_call_blocks.parse(
              expression_ref,
              opening,
              context,
              expression_parse_context.statement_continuation_or(@statement_continuation)
            ))
            next
          end
        end

        dot = @session.current_token
        break unless dot && dot.kind.dot?
        @session.consume_item
        name = with_method_name_tokens { @session.current_token }
        if name.nil? && method_name_after_newlines?(expression_parse_context.macro_names?)
          @session.unsupported(dot.span, "a method name on the line after its dot is outside the parser slice")
        end
        if name && name.kind.left_bracket? && @session.node_for(expression_ref).kind.implicit_block_receiver?
          if access = parse_index_access_after(expression_ref, context, expression_parse_context, dot.span)
            value = index_access_value(expression_ref, access)
            return value if value.assignment_target
            expression = value
            next
          end
        end
        if name && name.kind.keyword? && name.value == "is_a?"
          expression = ExpressionValue.node(@is_a_predicates.parse_after(expression_ref, dot, name))
          next
        end
        if name && name.kind.keyword? && name.value == RespondsToPredicateSyntax::KEYWORD && !expression_parse_context.macro_names?
          if @session.in_receiver_shorthand_body? && receiver_shorthand_marker_on_receiver_spine?(expression_ref)
            @session.unsupported(name.span, "responds_to? on an implicit block receiver is outside the explicit receiver slice")
          end
          expression = ExpressionValue.node(@responds_to_predicates.parse_after(expression_ref, name, context, expression_parse_context))
          next
        end
        if name && name.kind.bang?
          @session.unsupported(name.span, "receiver suffix negation is outside the admitted expression slice")
        end
        if name && name.value == "[]=" && receiver_shorthand_marker_on_receiver_spine?(expression_ref)
          @session.unsupported(name.span, "index writes on receiver shorthand expressions are outside the index-read slice")
        end
        if name && name.kind.instance_variable?
          if @session.contains_receiver_shorthand_marker?(expression_ref)
            @session.unsupported(name.span, "instance-variable suffixes on receiver shorthand are outside the method expression slice")
          end
          layout = SyntaxSourceLayout.new(@session.revision)
          unless layout.valid_instance_variable_spelling?(name.value)
            @session.unsupported(name.span, "receiver instance-variable spelling is outside the SourceSpan slice")
          end
          receiver_span = @session.span_for(expression_ref)
          unless layout.valid_receiver_instance_variable_layout?(receiver_span, name.span)
            @session.unsupported(name.span, "receiver instance-variable dot corridor is outside the SourceSpan slice")
          end
          @session.consume_item
          expression = ExpressionValue.node(@session.append(
            SyntaxNodeKind::ReadInstanceVar,
            @session.source_span(receiver_span.start_byte, name.span.end_byte),
            name: name.value,
            children: [expression_ref],
            name_span: name.span
          ))
          next
        end
        unless name && (generic_receiver_method_name?(name, expression_parse_context.macro_names?) ||
               ContextualNameGrammar.when_receiver_operator_name?(name.kind, name.value))
          if @session.in_receiver_shorthand_body? && name && name.value.in?("as", "is_a?", "responds_to?")
            @session.unsupported(name.span, "special receiver shorthand suffix is outside the admitted expression slice")
          end
          if name && name.kind.left_bracket?
            @session.unsupported(name.span, "an index method name after '.' is outside the parser slice")
          end
          @session.refuse_line_continuation_after!(1, "a call")
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a method name after '.'")
        end

        operator_name = ContextualNameGrammar.when_receiver_operator_spelling?(name.value)
        receiver_command_arguments = with_method_name_tokens do
          command_ahead = command_arguments_ahead?(name,
            respect_binding: false,
            allow_parenthesized_argument: false)
          @session.consume_item
          command_ahead
        end
        if assignment = @session.peek_after_ignored(0).as?(ParseToken)
          if assignment.kind.assign?
            if operator_name
              @session.reject(assignment.span, ParseIssueCode::InvalidAssignmentTarget, "an operator call is not an assignment target")
            end
            if receiver_shorthand_marker_on_receiver_spine?(expression_ref)
              @session.unsupported(assignment.span, "writes on receiver shorthand expressions are outside the index-read slice")
            end
            receiver_span = @session.span_for(expression_ref)
            target = PlainAssignmentTarget.property_write(
              expression_ref,
              name,
              @session.source_span(receiver_span.start_byte, name.span.end_byte)
            )
            expression = ExpressionValue.node(@plain_assignments.parse(target, context) do |selected_target, selected_assignment, rhs_context|
              parse(rhs_context, expression_parse_context: expression_parse_context)
            end)
            next
          end
        end

        receiver_span = @session.span_for(expression_ref)
        property_span = @session.source_span(receiver_span.start_byte, name.span.end_byte)
        if operator = @op_assignments.operator_after_expression_span(property_span)
          if operator_name
            @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "an operator call is not an assignment target")
          end
          if receiver_shorthand_marker_on_receiver_spine?(expression_ref)
            @session.unsupported(operator.span, "writes on receiver shorthand expressions are outside the index-read slice")
          end
          target = PlainAssignmentTarget.property_read(expression_ref, name, property_span)
          expression = ExpressionValue.node(@op_assignments.parse(
            target,
            operator,
            context,
            ->(rhs_context : StatementContext) { parse(rhs_context, expression_parse_context: expression_parse_context) }
          ))
          next
        end

        unless receiver_command_arguments
          if @session.multiplicative_operator_source_candidate_after?(name.span.end_byte)
            receiver_span = @session.span_for(expression_ref)
            receiver_call = @session.append(
              SyntaxNodeKind::Call,
              @session.source_span(receiver_span.start_byte, name.span.end_byte),
              name: name.value,
              children: [expression_ref],
              call_form: CallForm::Receiver,
              name_span: name.span
            )
            if @session.multiplicative_operator_candidate_after?(name.span.end_byte, receiver_call) { receiver_call }
              return ExpressionValue.node(receiver_call)
            end
          end
        end

        unless receiver_command_arguments || @session.floor_division_candidate_after?(name.span.end_byte)
          if opening = @session.current_token
            if opening.kind.left_paren?
              slot = @shorthand_blocks.receiver_argument_slot(expression_ref, name, opening)
              arguments, closing, shorthand = parse_arguments(
                opening,
                context,
                shorthand_slot: slot,
                expression_parse_context: expression_parse_context.fresh_expression_boundary,
                allow_block_argument: true
              )
              refuse_named_operator_arguments!(name, arguments) if operator_name
              receiver_span = @session.span_for(expression_ref)
              call_form = if shorthand
                            arguments.size == 1 ? CallForm::ReceiverParenthesizedShorthand : CallForm::ReceiverParenthesizedShorthandWithArguments
                          else
                            CallForm::ReceiverParenthesized
                          end
              expression = ExpressionValue.node(@session.append(
                SyntaxNodeKind::Call,
                @session.source_span(receiver_span.start_byte, closing.span.end_byte),
                name: name.value,
                children: [expression_ref] + arguments,
                call_form: call_form,
                name_span: name.span
              ))
              next
            end
          end
        end

        if receiver_command_arguments
          @session.skip_horizontal_and_comments
          slot = @shorthand_blocks.receiver_command_argument_slot(expression_ref, name)
          arguments = parse_command_argument_list(context, expression_parse_context, slot)
          refuse_named_operator_arguments!(name, arguments) if operator_name
          last_argument = arguments.last || raise ArgumentError.new("receiver command parsed without an argument")
          expression = ExpressionValue.node(@session.append(
            SyntaxNodeKind::Call,
            @session.source_span(receiver_span.start_byte, @session.span_for(last_argument).end_byte),
            name: name.value,
            children: [expression_ref] + arguments,
            call_form: CallForm::ReceiverCommandArguments,
            name_span: name.span
          ))
          next
        end

        expression = ExpressionValue.node(@session.append(
          SyntaxNodeKind::Call,
          @session.source_span(receiver_span.start_byte, name.span.end_byte),
          name: name.value,
          children: [expression_ref],
          call_form: CallForm::Receiver,
          name_span: name.span
        ))
      end
      expression
    end

    private def parse_index_access_after(
      receiver : NodeRef,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      shorthand_dot_span : SourceSpan? = nil,
    ) : ParsedIndexAccess?
      @index_accesses.parse_after(receiver, true, shorthand_dot_span) do
        refuse_named_index_argument!
        if @call_argument_splats.marker_at_argument_start?
          @call_argument_splats.parse do
            parse_value_required(
              context,
              "index argument",
              with_argument_root(context, expression_parse_context.fresh_expression_boundary)
            )
          end
        elsif @out_arguments.marker_at_argument_start?
          parse_out_argument(expression_parse_context)
        else
          parse_value_required(
            context,
            "index argument",
            with_argument_root(context, expression_parse_context.fresh_expression_boundary)
          )
        end
      end
    end

    # `a[1, by: 2]` passes a named argument; without this check the label would
    # be read as the target of a typed local declaration.
    private def refuse_named_index_argument! : Nil
      return unless NamedCallArgumentParser.new(@session).named_argument_ahead?

      token = @session.current_token
      @session.unsupported(token ? token.span : @session.eof_span, "named index arguments are outside the index access slice")
    end

    private def index_access_value(receiver : NodeRef, access : ParsedIndexAccess) : ExpressionValue
      unless @session.multiplicative_operator_source_candidate_after?(access.span.end_byte)
        if assignment = @session.current_token
          if assignment.kind.assign?
            if receiver_shorthand_marker_on_receiver_spine?(receiver)
              @session.unsupported(assignment.span, "index writes on receiver shorthand expressions are outside the index-read slice")
            end
            return ExpressionValue.pending(PlainAssignmentTarget.index(access))
          end
        end
        if operator = @op_assignments.operator_after_expression_span(access.span)
          if receiver_shorthand_marker_on_receiver_spine?(receiver)
            @session.unsupported(operator.span, "index writes on receiver shorthand expressions are outside the index-read slice")
          end
          return ExpressionValue.pending(PlainAssignmentTarget.index(access))
        end
      end
      ExpressionValue.node(@index_reads.publish(access))
    end

    private def receiver_shorthand_marker_on_receiver_spine?(root : NodeRef) : Bool
      current = root
      loop do
        node = @session.node_for(current)
        return true if node.kind.implicit_block_receiver?

        receiver = case node.kind
                   when .call?
                     form = node.call_form
                     unless form && (form.receiver? || form.receiver_parenthesized? ||
                            form.receiver_parenthesized_shorthand? || form.receiver_parenthesized_shorthand_with_arguments? ||
                            form.receiver_command_arguments? || form.index_read? || form.index_read_safe?)
                       return false
                     end
                     node.children.first?
                   when .call_with_block?
                     return false unless node.children.size == 2 &&
                                         @session.node_for(node.children[0]).kind.call? &&
                                         @session.node_for(node.children[1]).kind.block?
                     node.children.first?
                   when .is_a_predicate?, .nil_predicate?, .nilable_cast?, .cast?, .not?
                     node.children.first?
                   else
                     return false
                   end
        return false unless receiver
        current = receiver.not_nil!
      end
    end

    private def pending_assignment_target(context : StatementContext) : ExpressionValue?
      token = @session.expression_start_token(context)
      return nil unless token
      kind = token.kind
      target = if kind.underscore?
                 PlainAssignmentTarget.discard(token, prefix_consumed: true)
               elsif ContextualNameGrammar.local_assignment_target?(kind, token.value)
                 PlainAssignmentTarget.local(token, prefix_consumed: true)
               elsif kind.instance_variable?
                 PlainAssignmentTarget.instance_variable(token, prefix_consumed: true)
               elsif kind.class_variable?
                 PlainAssignmentTarget.class_variable(token, prefix_consumed: true)
               elsif kind.special_variable?
                 following = @session.peek_after_ignored(1).as?(ParseToken)
                 return nil unless following && following.kind.assign?
                 PlainAssignmentTarget.special_variable(token, prefix_consumed: true)
               else
                 return nil
               end
      following = @session.peek_after_ignored(1).as?(ParseToken)
      compound_operator = kind.class_variable? || kind.special_variable? ? nil : @op_assignments.operator_after_target(token)
      return nil unless following && (following.kind.assign? || compound_operator != nil ||
                        (multi_assignment_root_target?(token) && following.kind.comma?))

      @session.consume_item
      ExpressionValue.pending(target)
    end

    private def multi_assignment_start?(target : PlainAssignmentTarget, token : ParseToken) : Bool
      token.kind.comma? && @session.multi_assignment_allowed?(@statement_context, @statement_slot) &&
        @statement_start_byte == target.span.start_byte
    end

    private def multi_assignment_root_target?(token : ParseToken) : Bool
      @session.multi_assignment_allowed?(@statement_context, @statement_slot) &&
        @statement_start_byte == token.span.start_byte
    end

    private def materialize_expression_value(
      value : ExpressionValue,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : NodeRef
      value.materialize do |target|
        case target.kind
        when .index?
          access = target.index_access || raise ArgumentError.new("indexed expression target is missing access metadata")
          @index_reads.publish(access)
        when .local?
          token = target.token || raise ArgumentError.new("local expression target is missing its token")
          parse_name(token, expression_parse_context)
        when .discard?
          token = target.token || raise ArgumentError.new("discard expression target is missing its token")
          refuse_discard_read!(token)
        when .instance_variable?
          token = target.token || raise ArgumentError.new("instance-variable expression target is missing its token")
          @session.append(SyntaxNodeKind::InstanceVariable, token.span, name: token.value)
        when .class_variable?
          token = target.token || raise ArgumentError.new("class-variable expression target is missing its token")
          name = validated_class_variable_name(token)
          @session.append(SyntaxNodeKind::ClassVariable, token.span, name: name)
        when .special_variable?
          token = target.token || raise ArgumentError.new("special-variable expression target is missing its token")
          @session.append(SyntaxNodeKind::SpecialVariable, token.span, name: token.value)
        else
          raise ArgumentError.new("unknown expression assignment target kind")
        end
      end
    end

    private def consume_receiver_postfix_line_break_before_dot!(expression : ExpressionValue) : Nil
      item = @session.current_item
      return unless item.is_a?(ParseTrivia) && item.kind.newline?

      offset = 0
      found_dot = false
      while item = @session.raw_item_at(offset)
        if trivia = item.as?(ParseTrivia)
          return unless trivia.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment)
          offset += 1
          next
        end

        token = item.as?(ParseToken)
        return unless token && token.kind.dot?
        found_dot = true
        break
      end
      return unless found_dot
      return if direct_shorthand_is_a_predicate?(expression)

      while item = @session.current_item
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.consume_item
      end
    end

    private def direct_shorthand_is_a_predicate?(expression : ExpressionValue) : Bool
      ref = expression.materialized_ref
      return false unless ref

      predicate = @session.node_for(ref)
      predicate.kind.is_a_predicate? && predicate.children.size == 2 &&
        @session.node_for(predicate.children.first).kind.implicit_block_receiver?
    end

    private def valid_brace_call_callee?(expression : NodeRef) : Bool
      return true if @session.implicit_call_without_arguments?(expression)

      call = @session.node_for(expression)
      return false unless call.kind.call?
      return false if call.children.any? { |ref| @session.node_for(ref).kind.block_argument? }

      form = call.call_form
      return false unless form

      receiver_slot = case form
                      when CallForm::Receiver
                        return false unless call.children.size == 1
                        1
                      when CallForm::ReceiverParenthesized
                        return false if call.children.empty?
                        1
                      when CallForm::ReceiverCommandArguments
                        return false unless command_call_has_named_arguments?(call)
                        1
                      when CallForm::ImplicitArguments
                        return false unless command_call_has_named_arguments?(call)
                        0
                      when CallForm::ParenthesizedDirect
                        return false unless parenthesized_direct_call_without_block_children?(expression)
                        0
                      else
                        return false
                      end

      call.children.skip(receiver_slot).none? do |argument_ref|
        @session.node_for(argument_ref).kind.in?(
          SyntaxNodeKind::ShorthandBlock,
          SyntaxNodeKind::BlockArgument,
          SyntaxNodeKind::Block
        )
      end
    end

    private def command_call_has_named_arguments?(call : SyntaxNode) : Bool
      case call.call_form
      when CallForm::ImplicitArguments
        call.children.any? { |ref| @session.node_for(ref).kind.named_argument? }
      when CallForm::ReceiverCommandArguments
        roles = call.receiver_argument_children
        !!(roles && roles[1].any? { |ref| @session.node_for(ref).kind.named_argument? })
      else
        false
      end
    end

    private def reject_empty_typed_hash_postfix!(expression : NodeRef) : Nil
      return unless @session.empty_typed_hash_expression?(expression)

      item = @session.current_item
      return unless item

      if token = item.as?(ParseToken)
        if token.kind.left_bracket? || token.kind.dot? || token.kind.question? ||
           token.kind.keyword? && token.value.in?("nil?", "as?")
          @session.unsupported(token.span, "postfix composition on an empty typed hash is outside the expression slice")
        end
      elsif unsupported = item.as?(ParseUnsupported)
        if unsupported.span.start_byte < @session.revision.byte_size &&
           @session.revision.byte_at(unsupported.span.start_byte) == 0x3f_u8
          @session.unsupported(unsupported.span, "postfix composition on an empty typed hash is outside the expression slice")
        end
      end
    end

    private def reject_typed_array_postfix!(expression : NodeRef) : Nil
      return unless @session.node_for(expression).kind.array_literal?

      item = @session.current_item
      return unless item

      if token = item.as?(ParseToken)
        if token.kind.left_bracket? || token.kind.dot? || token.kind.question? ||
           token.kind.keyword? && token.value.in?("nil?", "as?")
          @session.unsupported(token.span, "postfix composition on a typed array literal is outside the expression slice")
        end
      elsif unsupported = item.as?(ParseUnsupported)
        if unsupported.span.start_byte < @session.revision.byte_size &&
           @session.revision.byte_at(unsupported.span.start_byte) == 0x3f_u8
          @session.unsupported(unsupported.span, "postfix composition on a typed array literal is outside the expression slice")
        end
      end
    end

    private def method_name_after_newlines?(macro_names : Bool) : Bool
      offset = 0
      while @session.raw_item_at(offset).is_a?(ParseTrivia)
        offset += 1
      end
      following = @session.raw_item_at(offset).as?(ParseToken)
      return false unless following

      following.kind.keyword? || following.kind.left_bracket? || generic_receiver_method_name?(following, macro_names) ||
        ContextualNameGrammar.when_receiver_operator_name?(following.kind, following.value)
    end

    # `x.//(y)`: right after a dot a slash spells a method name and never
    # opens a regex.
    private def with_method_name_tokens(& : -> T) : T forall T
      item = @session.raw_item_at(0)
      if item && item.span.start_byte < @session.revision.byte_size &&
         @session.revision.byte_at(item.span.start_byte) == '/'.ord.to_u8
        @session.with_multiplicative_tokens { yield }
      else
        yield
      end
    end

    private def refuse_named_operator_arguments!(name : ParseToken, arguments : Array(NodeRef)) : Nil
      return if name.kind == LexTokenKind::Tilde
      return unless arguments.any? { |argument| @session.node_for(argument).kind.named_argument? }

      @session.unsupported(name.span, "named arguments of an operator call are outside the parser slice")
    end

    private def generic_receiver_method_name?(token : ParseToken, macro_names : Bool = false) : Bool
      (token.kind.identifier? && !token.value.in?("_?", "_!")) || token.kind.constant? || token.kind == LexTokenKind::Tilde ||
        (token.kind == LexTokenKind::EqualEqual && token.value == "==") ||
        (token.kind == LexTokenKind::TripleEqual && token.value == "===") ||
        (token.kind.keyword? && (macro_names && token.value == "nil?" || !token.value.in?("as", "as?", "is_a?", "responds_to?", "nil?"))) ||
        (token.kind.in?(LexTokenKind::BitwiseAnd, LexTokenKind::Pipe, LexTokenKind::BitwiseXor,
          LexTokenKind::ShiftLeft, LexTokenKind::ShiftRight) && token.value.in?("&", "|", "^", "<<", ">>"))
    end

    private def parse_direct_call(
      name : ParseToken,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      @session.consume_item
      opening = @session.current_token || @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected '(' after method name")
      slot = @shorthand_blocks.direct_argument_slot(name, opening)
      arguments, closing, shorthand = parse_arguments(
        opening,
        context,
        shorthand_slot: slot,
        expression_parse_context: expression_parse_context.fresh_expression_boundary,
        allow_block_argument: true
      )
      @session.append(
        SyntaxNodeKind::Call,
        @session.source_span(name.span.start_byte, closing.span.end_byte),
        name: name.value,
        children: arguments,
        call_form: shorthand ? CallForm::ParenthesizedDirectShorthand : CallForm::ParenthesizedDirect,
        name_span: name.span
      )
    end

    private def parse_command_call(
      name : ParseToken,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      @session.consume_item
      @session.skip_horizontal_and_comments
      slot = @shorthand_blocks.direct_command_argument_slot(name)
      arguments = parse_command_argument_list(context, expression_parse_context, slot)
      last_argument = arguments.last || raise ArgumentError.new("command call parsed without an argument")
      @session.append(
        SyntaxNodeKind::Call,
        @session.source_span(name.span.start_byte, @session.span_for(last_argument).end_byte),
        name: name.value,
        children: arguments,
        call_form: CallForm::ImplicitArguments,
        name_span: name.span
      )
    end

    private def parse_command_argument_list(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      shorthand_slot : ShorthandArgumentSlot?,
    ) : Array(NodeRef)
      named_arguments = NamedCallArgumentParser.new(@session)
      arguments = [] of NodeRef
      loop do
        argument_start = @session.expression_start_item(context)
        if token = argument_start.as?(ParseToken)
          if @call_argument_splats.marker_at_argument_start?
            if named_arguments.saw_named_arguments?
              @session.reject(token.span, ParseIssueCode::ExpectedExpression,
                "a positional splat cannot follow a named call argument")
            end
            argument = @call_argument_splats.parse do
              parse_value_required(
                context,
                "command-call splat operand",
                with_argument_root(context, expression_parse_context.defer_to_enclosing_call)
              )
            end
            named_arguments.record_positional_argument!
            arguments << argument
          elsif @shorthand_blocks.marker_at_argument_start?
            slot = shorthand_slot || @session.unsupported(
              @session.current_token.try(&.span) || @session.eof_span,
              "command-call shorthand is outside an authorized call-argument slot"
            )
            arguments << @shorthand_blocks.parse(slot, arguments) do |receiver|
              parse_receiver_shorthand_body(receiver, context, expression_parse_context)
            end
            @session.skip_horizontal_and_comments
            if delimiter = @session.current_token
              if delimiter.kind.comma?
                @session.unsupported(delimiter.span, "shorthand block must be the final command-call argument")
              end
            end
            break
          elsif block_argument_marker_at_argument_start?
            arguments << parse_block_argument(
              context,
              with_argument_root(context, expression_parse_context.defer_to_enclosing_call)
            )
            @session.skip_horizontal_and_comments
            if delimiter = @session.current_token
              if delimiter.kind.comma?
                @session.unsupported(delimiter.span, "an explicit block argument must be the final command-call argument")
              end
            end
            break
          elsif named_arguments.named_argument_ahead?
            arguments << named_arguments.parse do
              if @out_arguments.marker_at_argument_start?
                parse_out_argument(expression_parse_context)
              else
                reject_missing_command_argument_value!
                parse_value_required(
                  context,
                  "named command-call argument value",
                  with_argument_root(context, expression_parse_context.for_command_named_argument_value)
                )
              end
            end
          else
            if named_arguments.saw_named_arguments?
              reject_missing_command_argument_value!
              @session.unsupported(token.span,
                "positional argument cannot follow a named call argument")
            end
            arguments << if @out_arguments.marker_at_argument_start?
              parse_out_argument(expression_parse_context)
            else
              parse_value_required(
                context,
                "command-call argument",
                with_argument_root(context, expression_parse_context.defer_to_enclosing_call)
              )
            end
            named_arguments.record_positional_argument!
          end
        else
          if named_arguments.saw_named_arguments?
            reject_missing_command_argument_value!
            span = @session.current_token.try(&.span) || @session.current_item.try(&.span) || @session.eof_span
            @session.unsupported(span,
              "positional argument cannot follow a named call argument")
          end
          arguments << parse_value_required(
            context,
            "command-call argument",
            with_argument_root(context, expression_parse_context.defer_to_enclosing_call)
          )
          named_arguments.record_positional_argument!
        end
        @session.skip_horizontal_and_comments
        delimiter = @session.current_token
        if delimiter && delimiter.kind.colon? && @session.node_for(arguments.last).kind.in?(SyntaxNodeKind::StringLiteral, SyntaxNodeKind::InterpolatedString)
          # Crystal reads the label `"a":` here even after an open `?`.
          @session.unsupported(delimiter.span, "quoted named arguments are outside the command-call slice")
        end
        break unless delimiter && delimiter.kind.comma?

        @session.consume_item
        skip_argument_layout
        following = @session.current_token
        if following && (following.kind.right_paren? || following.kind.right_bracket? || following.kind.right_brace?)
          @session.unsupported(delimiter.span, "a trailing comma after command-call arguments is outside the command-call slice")
        end
      end
      arguments
    end

    private def reject_missing_command_argument_value! : Nil
      item = @session.current_item
      missing_value = item.nil? || item.is_a?(ParseToken) && item.kind.keyword? && item.value == "end"
      return unless missing_value

      @session.reject(
        item.try(&.span) || @session.eof_span,
        ParseIssueCode::ExpectedExpression,
        "expected a command-call argument value"
      )
    end

    private def parse_block_argument(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      amp = @session.current_token
      unless amp && amp.kind.bitwise_and? && @session.revision.byte_at(amp.span.start_byte) == '&'.ord.to_u8 &&
             block_argument_marker_at_argument_start?
        @session.reject(@session.current_item.try(&.span) || @session.eof_span,
          ParseIssueCode::ExpectedExpression, "expected an adjacent '&' block argument")
      end

      amp_span = amp.not_nil!.span
      @session.consume_item
      operand_start = @session.current_item.try(&.span.start_byte)
      unless operand_start == amp_span.end_byte
        @session.reject(amp_span, ParseIssueCode::ExpectedExpression, "block argument operand must follow '&' without trivia")
      end

      operand = parse_value_required(context, "block argument operand", expression_parse_context)
      operand_span = @session.span_for(operand)
      @session.append(
        SyntaxNodeKind::BlockArgument,
        @session.source_span(amp_span.start_byte, operand_span.end_byte),
        children: [operand]
      )
    end

    private def command_call_with_arguments?(expression : NodeRef) : Bool
      call = @session.node_for(expression)
      call.kind.call? && call.call_form == CallForm::ImplicitArguments && !call.children.empty? &&
        call.children.none? { |argument| @session.node_for(argument).kind.block_argument? }
    end

    private def receiver_command_call_with_arguments?(expression : NodeRef) : Bool
      call = @session.node_for(expression)
      return false unless call.kind.call? && call.call_form == CallForm::ReceiverCommandArguments

      roles = call.receiver_argument_children
      return false unless roles

      receiver_ref, arguments = roles
      !receiver_ref.nil? && !arguments.empty? &&
        arguments.none? { |argument| @session.node_for(argument).kind.block_argument? }
    end

    private def parse_arguments(
      opening : ParseToken,
      context : StatementContext,
      shorthand_slot : ShorthandArgumentSlot? = nil,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
      allow_annotation_whitespace_separators : Bool = false,
      allow_block_argument : Bool = false,
      allow_call_argument_splat : Bool = true,
    ) : Tuple(Array(NodeRef), ParseToken, Bool)
      @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected '(' before arguments") unless opening.kind.left_paren?
      @session.consume_item
      named_argument_parser = NamedCallArgumentParser.new(@session)
      @session.with_nesting(opening.span, "call arguments") do
        skip_argument_layout
        arguments = [] of NodeRef
        shorthand = false
        unless @session.expression_start_item(context).as?(ParseToken).try(&.kind.right_paren?)
          shorthand = parse_regular_arguments(
            arguments,
            context,
            named_argument_parser,
            shorthand_slot,
            expression_parse_context,
            allow_annotation_whitespace_separators,
            allow_block_argument,
            allow_call_argument_splat
          )
        end

        closing = @session.current_token
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call") unless closing
        @session.reject(closing.span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call") unless closing.kind.right_paren?
        @session.consume_item
        {arguments, closing, shorthand}
      end
    end

    private def parse_regular_arguments(
      arguments : Array(NodeRef),
      context : StatementContext,
      named_argument_parser : NamedCallArgumentParser,
      shorthand_slot : ShorthandArgumentSlot?,
      expression_parse_context : ExpressionParseContext,
      allow_annotation_whitespace_separators : Bool,
      allow_block_argument : Bool,
      allow_call_argument_splat : Bool,
    ) : Bool
      shorthand = false
      loop do
        argument_start = @session.expression_start_item(context)
        if token = argument_start.as?(ParseToken)
          if @call_argument_splats.marker_at_argument_start?
            @session.unsupported(token.span, "call argument splats are outside this argument owner") unless allow_call_argument_splat
            if named_argument_parser.saw_named_arguments?
              @session.reject(token.span, ParseIssueCode::ExpectedExpression,
                "a positional splat cannot follow a named call argument")
            end
            splat = @call_argument_splats.parse do
              parse_value_required(
                context,
                "call argument splat operand",
                with_argument_root(context, expression_parse_context.fresh_expression_boundary)
              )
            end
            named_argument_parser.record_positional_argument!
            arguments << splat
          elsif @shorthand_blocks.marker_at_argument_start?
            slot = shorthand_slot || @session.unsupported(
              @session.current_token.try(&.span) || @session.eof_span,
              "receiver shorthand is outside an authorized receiver-call argument slot"
            )
            arguments << @shorthand_blocks.parse(slot, arguments) do |receiver|
              parse_receiver_shorthand_body(receiver, context, expression_parse_context)
            end
            shorthand = true
            skip_argument_layout
            item = @session.current_item
            unless item.as?(ParseToken).try(&.kind.right_paren?)
              message = if slot.receiver != nil && arguments.size == 1
                          "shorthand block must be the sole receiver-call argument"
                        else
                          "shorthand block must be the final parenthesized call argument"
                        end
              @session.unsupported(item ? item.span : @session.eof_span, message)
            end
            break
          elsif block_argument_marker_at_argument_start?
            @session.unsupported(token.span,
              "explicit block arguments are outside this parenthesized call slot") unless allow_block_argument
            arguments << parse_block_argument(
              context,
              with_argument_root(context, expression_parse_context.fresh_expression_boundary)
            )
            skip_argument_layout
            unless @session.current_token.try(&.kind.right_paren?)
              @session.unsupported(@session.current_item.try(&.span) || @session.eof_span,
                "an explicit block argument must be the final parenthesized call argument")
            end
            break
          elsif token.kind.comma? || token.kind.right_paren?
            # An annotation argument may end its line before the comma.
            if annotation_argument_separator?(arguments, token, allow_annotation_whitespace_separators) &&
               line_break_before_comma?(arguments.last, token)
              @session.unsupported(token.span, "a line break before a comma in annotation arguments is outside the parser slice")
            end
            @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected a call argument")
          elsif named_argument_parser.named_argument_ahead?
            arguments << named_argument_parser.parse do
              if @out_arguments.marker_at_argument_start?
                parse_out_argument(expression_parse_context, annotation_slot: !allow_call_argument_splat)
              else
                value_context = with_argument_root(context, expression_parse_context.fresh_expression_boundary)
                parse(
                  context,
                  expression_parse_context: value_context
                )
              end
            end
          else
            if named_argument_parser.saw_named_arguments?
              @session.unsupported(token.span, "positional argument cannot follow a named call argument")
            end
            positional_argument = if @out_arguments.marker_at_argument_start?
                                    parse_out_argument(expression_parse_context, annotation_slot: !allow_call_argument_splat)
                                  else
                                    parse_value_required(
                                      context,
                                      "call argument",
                                      with_argument_root(context, expression_parse_context.fresh_expression_boundary)
                                    )
                                  end
            named_argument_parser.record_positional_argument!
            arguments << positional_argument
          end
        elsif item = argument_start
          if item.is_a?(ParseStringOpen) || item.is_a?(ParseRegexOpen)
            if named_argument_parser.saw_named_arguments?
              @session.unsupported(item.span, "positional argument cannot follow a named call argument")
            end
            positional_argument = parse_value_required(
              context,
              "call argument",
              with_argument_root(context, expression_parse_context.fresh_expression_boundary)
            )
            named_argument_parser.record_positional_argument!
            arguments << positional_argument
          else
            @session.reject(item.span, ParseIssueCode::ExpectedExpression, "expected a call argument")
          end
        else
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call")
        end
        @session.skip_horizontal_and_comments
        item = @session.current_item
        case item
        when ParseToken
          if item.kind.comma?
            @session.consume_item
            skip_argument_layout
            if @session.current_token.try(&.kind.right_paren?)
              break
            end
          elsif item.kind.right_paren?
            break
          elsif annotation_argument_separator?(arguments, item, allow_annotation_whitespace_separators)
            # Crystal annotations permit whitespace between direct arguments.
            # Ordinary calls keep the existing comma-only policy.
          elsif allow_annotation_whitespace_separators && @session.node_for(arguments.last).kind.named_argument?
            @session.reject(item.span, ParseIssueCode::ExpectedRightParen, "expected ',' between named annotation arguments")
          else
            @session.unsupported(item.span, "call argument form is outside the SourceSpan slice")
          end
        when ParseTrivia
          if item.kind.newline?
            skip_argument_layout
            closing = @session.current_item
            if closing.as?(ParseToken).try(&.kind.right_paren?)
              break
            elsif annotation_argument_separator?(arguments, closing, allow_annotation_whitespace_separators)
              # A newline is an annotation argument boundary after a complete
              # expression; the following iteration parses the next argument.
            elsif closing
              @session.reject(closing.span, ParseIssueCode::ExpectedRightParen, "expected ')' after a multiline call argument")
            else
              @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call")
            end
          else
            @session.unsupported(item.span, "call argument form is outside the SourceSpan slice")
          end
        when nil
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call")
        else
          @session.unsupported(item.span, "call argument form is outside the SourceSpan slice")
        end
        break if @session.current_token.try(&.kind.right_paren?)
      end
      shorthand
    end

    private def line_break_before_comma?(argument : NodeRef, comma : ParseToken) : Bool
      argument_end = @session.span_for(argument).end_byte
      layout = SyntaxSourceLayout.new(@session.revision)
      layout.skip_complete_syntax_trivia(argument_end, comma.span.start_byte) == comma.span.start_byte &&
        !layout.line_terminator_free?(argument_end, comma.span.start_byte)
    end

    private def annotation_argument_separator?(
      arguments : Array(NodeRef),
      following : ParseEvent?,
      allow_annotation_whitespace_separators : Bool,
    ) : Bool
      return false unless allow_annotation_whitespace_separators
      return false if arguments.empty?
      return false if @session.node_for(arguments.last).kind.named_argument?
      return false unless following
      return false unless following.is_a?(ParseToken) || following.is_a?(ParseStringOpen) ||
                          following.is_a?(ParseRegexOpen) || regex_literal_open_ahead?

      previous_end = @session.span_for(arguments.last).end_byte
      previous_end < following.span.start_byte
    end

    # Newlines are admitted only at the explicit argument-list boundaries.
    # The caller checks for a comma before invoking this after an expression,
    # so a comma on the next line cannot become a separator retroactively.
    private def skip_argument_layout : Nil
      loop do
        @session.skip_horizontal_and_comments
        item = @session.raw_item_at(0)
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.consume_item
      end
    end

    private def parse_parenthesized(
      opening : ParseToken,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      @session.consume_item
      @session.with_nesting(opening.span, "parenthesized expression") do
        @session.skip_horizontal_and_comments
        while item = @session.raw_item_at(0)
          break unless item.is_a?(ParseTrivia) && item.kind.newline?
          @session.consume_item
          @session.skip_horizontal_and_comments
        end
        # Grouping uses the same expression grammar as the surrounding call.
        inner = parse(context, expression_parse_context: expression_parse_context.fresh_expression_boundary)
        inner = @postfix_controls.parse(
          inner,
          context,
          ->(condition_context : StatementContext) do
            parse_condition_with_call_block(
              condition_context,
              expression_parse_context.statement_continuation_or(@statement_continuation),
              false,
              enclosing_expression_context: expression_parse_context
            )
          end
        )
        @session.skip_horizontal_and_comments
        while item = @session.current_item
          break unless item.is_a?(ParseTrivia) && item.kind.newline?
          @session.consume_item
          @session.skip_horizontal_and_comments
        end
        closing = @session.current_token
        unless closing && closing.kind.right_paren?
          item = @session.current_item
          if item
            if item.is_a?(ParseToken) && item.kind.semicolon?
              @session.unsupported(item.span, "grouped statement sequences are outside the SourceSpan slice")
            end
            @session.unsupported(item.span, "parenthesized expression form is outside the SourceSpan slice")
          end
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close group")
        end
        @session.consume_item
        @session.append(
          SyntaxNodeKind::ExpressionsParen,
          @session.source_span(opening.span.start_byte, closing.span.end_byte),
          children: [inner]
        )
      end
    end

    private def parse_variant_application(path : NodeRef, opening : ParseToken, context : StatementContext) : NodeRef
      @session.with_nesting(opening.span, "enum variant application") do
        @session.consume_item
        children = [path]
        @session.skip_horizontal_and_comments
        if closing = @session.current_token
          if closing.kind.right_paren?
            @session.reject(closing.span, ParseIssueCode::UnexpectedToken, "variant application requires at least one argument")
          end
        end
        loop do
          @session.skip_horizontal_and_comments
          token = @session.current_token
          if @session.in_match_pattern? && token && token.kind.underscore?
            @session.consume_item
            children << @session.append(SyntaxNodeKind::WildcardPattern, token.span)
          elsif @session.in_match_pattern? && token && token.kind.identifier? &&
                !@session.peek_after_ignored(1).try { |item| item.as?(ParseToken).try(&.kind.left_paren?) }
            @session.consume_item
            children << @session.append(SyntaxNodeKind::Var, token.span, name: token.value)
          else
            children << parse(context)
          end
          @session.skip_horizontal_and_comments
          delimiter = @session.current_token
          unless delimiter
            @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after variant argument")
          end
          break if delimiter.kind.right_paren?
          unless delimiter.kind.comma?
            @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after variant argument")
          end
          @session.consume_item
        end
        closing = @session.current_token.not_nil!
        @session.consume_item
        @session.append(SyntaxNodeKind::VariantApplication,
          @session.source_span(@session.span_for(path).start_byte, closing.span.end_byte), children: children)
      end
    end

    private def parse_name(
      token : ParseToken,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : NodeRef
      refuse_discard_read!(token) if token.kind.underscore?
      if expression_parse_context.macro_names?
        return @session.append(SyntaxNodeKind::Var, token.span, name: token.value)
      end

      state = @session.binding_state(token.value)
      if state.try(&.initializing?)
        following = token_after_gap
        if following && (following.kind.left_brace? || (following.kind.keyword? && following.value == "do"))
          @session.unsupported(token.span, "a call with a block inside the assignment to its own name is outside the local slice")
        end
        @session.reject(token.span, ParseIssueCode::SelfInitialization, "#{token.value} is read before initialization")
      elsif state.try(&.bound?) && !token_after_gap.try(&.kind.left_brace?)
        # Crystal reads `x { … }` as a call with a block even when `x` is a local.
        @session.append(SyntaxNodeKind::Var, token.span, name: token.value)
      else
        @session.append(SyntaxNodeKind::Call, token.span, name: token.value, call_form: CallForm::Implicit, name_span: token.span)
      end
    end

    # Crystal parses `_` anywhere, since a macro may receive it, and refuses to
    # read it only later.
    private def refuse_discard_read!(token : ParseToken) : NoReturn
      if @session.language_profile.experimental_adamas?
        @session.reject(token.span, ParseIssueCode::InvalidAssignmentTarget, "discard target is not readable as an expression")
      end
      @session.unsupported(token.span, "'_' as a value is outside the parser slice")
    end

    private def token_after_gap : ParseToken?
      offset = 0
      while (trivia = @session.raw_item_at(offset).as?(ParseTrivia)) && trivia.kind.horizontal_space?
        offset += 1
      end
      @session.raw_item_at(offset).as?(ParseToken)
    end

    private def parse_name_atom(
      token : ParseToken,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      refuse_discard_read!(token) if token.kind.underscore? || token.value.in?("_?", "_!")
      if parenthesized_call_ahead?
        parse_direct_call(token, context, expression_parse_context)
      elsif command_arguments_ahead?(token, allow_signed_argument: !expression_parse_context.macro_names?)
        parse_command_call(token, context, expression_parse_context)
      elsif typed_local_declaration_ahead?(token, expression_parse_context)
        @typed_local_declarations.parse(token, context, expression_parse_context) do |initializer_context, initializer_expression_context|
          parse_value_required(initializer_context, "typed local initializer", initializer_expression_context)
        end
      else
        @session.consume_item
        parse_name(token, expression_parse_context)
      end
    end

    private def typed_local_declaration_ahead?(
      target : ParseToken,
      expression_parse_context : ExpressionParseContext,
    ) : Bool
      return false if expression_parse_context.ternary_arm?
      return false unless ContextualNameGrammar.typed_local_target?(target.kind, target.value)

      @session.with_scan_decision(LexScanDecision::TypeColon) do
        following = @session.peek_after_ignored(1)
        following.is_a?(ParseToken) && following.kind.colon?
      end
    end

    private def parse_out_argument(expression_parse_context : ExpressionParseContext, annotation_slot : Bool = false) : NodeRef
      if annotation_slot && (marker = @session.current_token)
        @session.unsupported(marker.span, "out arguments in annotations are outside the parser slice")
      end
      @out_arguments.parse(expression_parse_context.macro_names?) { skip_argument_layout }
    end

    private def with_argument_root(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : ExpressionParseContext
      root = @session.expression_start_item(context)
      root ? expression_parse_context.with_argument_root_byte(root.span.start_byte) : expression_parse_context
    end

    private def parse_integer(token : ParseToken) : NodeRef
      @numeric_literals.parse_integer(token)
    end

    private def parse_float(token : ParseToken) : NodeRef
      @numeric_literals.parse_float(token)
    end

    private def append_operator_call(operator : ParseToken, left : NodeRef, right : NodeRef) : NodeRef
      left_span = @session.span_for(left)
      right_span = @session.span_for(right)
      @session.append(
        SyntaxNodeKind::Call,
        @session.source_span(left_span.start_byte, right_span.end_byte),
        name: operator.value,
        children: [left, right],
        call_form: CallForm::Operator,
        name_span: operator.span
      )
    end

    private def ensure_operand_after!(operator : ParseToken, context : StatementContext) : Nil
      if item = @session.expression_start_item(context)
        if item.is_a?(ParseTrivia) && item.kind.newline?
          @session.unsupported(item.span, "line continuation after #{operator.value} is outside the SourceSpan slice")
        end
        if token = item.as?(ParseToken)
          if token.kind.in?(LexTokenKind::Comma, LexTokenKind::RightParen, LexTokenKind::Semicolon,
               LexTokenKind::Or, LexTokenKind::And, LexTokenKind::Pipe, LexTokenKind::BitwiseXor,
               LexTokenKind::BitwiseAnd, LexTokenKind::WrappingPlus, LexTokenKind::WrappingMinus,
               LexTokenKind::WrappingStar, LexTokenKind::ShiftLeft, LexTokenKind::ShiftRight,
               LexTokenKind::EqualEqual, LexTokenKind::NotEqual, LexTokenKind::TripleEqual, LexTokenKind::Less, LexTokenKind::LessEqual, LexTokenKind::Greater, LexTokenKind::GreaterEqual)
            @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
          end
        end
      else
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
      end
    end

    private def class_variable_compound_assignment_ahead?(target : ParseToken) : ParseToken?
      @op_assignments.operator_after_target(target)
    end

    private def parse_call_block(
      call_ref : NodeRef,
      opening : ParseToken,
      statements : StatementContinuation,
      body_context : StatementContext,
    ) : NodeRef
      @session.consume_item
      @session.with_nesting(opening.span, "call block") do
        parameters, header_span = @block_parameter_parser.parse_after_do
        body_parser = StatementBodyParser.new(@session)
        exception_clauses = ExceptionClauseParser.new(@session)
        body_parser.consume_opening_separators(body_context)
        body_refs = @session.with_call_block_binding_scope(parameters, opening.span.start_byte) do
          @session.with_loop_transfer_callback_scope do
            sequence = body_parser.parse_until_exception_boundary(
              statements,
              "call block",
              body_context,
              StatementSlot::CallBlockBody
            )
            if exception_clauses.clause_starts?(sequence)
              [exception_clauses.parse_implicit(sequence, statements, body_context)]
            else
              sequence.statements
            end
          end
        end
        ending = consume_call_block_end!
        block = @session.append(
          SyntaxNodeKind::Block,
          @session.source_span(opening.span.start_byte, ending.span.end_byte),
          children: body_refs,
          end_span: ending.span,
          block_parameters: parameters,
          header_span: header_span
        )
        call_span = @session.span_for(call_ref)
        @session.append(
          SyntaxNodeKind::CallWithBlock,
          @session.source_span(call_span.start_byte, ending.span.end_byte),
          children: [call_ref, block]
        )
      end
    end

    private def consume_call_block_end! : ParseToken
      token = @session.current_token
      if token && token.kind.keyword? && token.value == "end"
        @session.consume_item.as(ParseToken)
      elsif token
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected 'end' to close call block")
      else
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close call block")
      end
    end

    private def parenthesized_call_ahead? : Bool
      item = @session.raw_item_at(1)
      item.is_a?(ParseToken) && item.kind.left_paren?
    end

    private def command_arguments_ahead?(
      name : ParseToken,
      respect_binding : Bool = true,
      allow_parenthesized_argument : Bool = true,
      allow_signed_argument : Bool = true,
    ) : Bool
      horizontal_gap = @session.raw_item_at(1).as?(ParseTrivia)
      return false unless horizontal_gap && horizontal_gap.kind.horizontal_space?

      symbol_start = horizontal_gap.span.end_byte
      if symbol_start + 1 < @session.revision.byte_size &&
         @session.revision.byte_at(symbol_start) == ':'.ord.to_u8 &&
         SymbolLiteralSourceShape.ascii_start_byte?(@session.revision.byte_at(symbol_start + 1))
        symbol_argument = @session.with_symbol_literals { @session.peek_after_ignored(1) }
        return true if symbol_argument.as?(ParseToken).try(&.kind.symbol_literal?)
      end

      return false if respect_binding && @session.binding_state(name.value).try(&.bound?)
      return true if command_shorthand_argument_ahead?
      return true if command_block_argument_ahead?

      following_item = @session.peek_after_ignored(1)
      following = following_item.as?(ParseToken)
      return false if following && (logical_word_operator?(following) || negated_membership_tail(following, offset: 2))
      return true if following_item.is_a?(ParseStringOpen)
      regex_item = @session.with_regex_operand { @session.peek_after_ignored(1) }
      if regex_item = regex_item.as?(ParseRegexOpen)
        return command_regex_argument_prefix?(regex_item)
      end

      if following
        return @call_argument_splats.command_argument_ahead?(horizontal_gap) if following.kind.star?
        return true if @out_arguments.command_argument_ahead?(following)
        return pointer_of_parenthesized_ahead?(following) if following.kind.keyword? && following.value == "pointerof"
        return false if !allow_parenthesized_argument && following.kind.left_paren?
        if !allow_signed_argument && following.kind.in?(LexTokenKind::IntegerLiteral, LexTokenKind::FloatLiteral) &&
           following.value.bytesize > 1 && following.value.byte_at(0).in?(0x2b_u8, 0x2d_u8)
          return false
        end
        return true if following.kind.keyword? && ContextualNameGrammar.command_argument_value_keyword?(following.value)
        return allow_signed_argument if following.kind.proc_arrow?
        return true if command_prefix_argument?(following)
        ContextualNameGrammar.command_argument_keyword?(following.kind, following.value) ||
          following.kind.in?(LexTokenKind::Identifier, LexTokenKind::Underscore, LexTokenKind::Constant,
            LexTokenKind::IntegerLiteral, LexTokenKind::FloatLiteral, LexTokenKind::StringLiteral, LexTokenKind::CharLiteral,
            LexTokenKind::InstanceVariable, LexTokenKind::ClassVariable, LexTokenKind::LeftParen)
      else
        false
      end
    end

    # Signs that only start a value: `f !a`, `f ~a`, `f [a]` and `f ::A`.
    # Crystal reads `a !~ b` as a comparison and `a :: B` as an error.
    private def command_prefix_argument?(token : ParseToken) : Bool
      return true if token.kind.in?(LexTokenKind::Tilde, LexTokenKind::LeftBracket)
      return false unless token.kind.in?(LexTokenKind::Bang, LexTokenKind::DoubleColon)

      following = token.span.end_byte
      return true if following >= @session.revision.byte_size
      byte = @session.revision.byte_at(following)
      token.kind.bang? ? byte != 0x7e_u8 : !byte.in?(0x09_u8, 0x0a_u8, 0x0b_u8, 0x0c_u8, 0x0d_u8, 0x20_u8)
    end

    # In command-first-argument context Pin keeps `/=`, `//`, and slash
    # followed by ASCII whitespace in their operator roles. Later expression
    # operands are parsed through the regular forced-operand path.
    private def command_regex_argument_prefix?(opening : ParseRegexOpen) : Bool
      return true unless @session.revision.byte_at(opening.span.start_byte) == 0x2f_u8

      next_byte = opening.span.end_byte
      return true if next_byte >= @session.revision.byte_size

      byte = @session.revision.byte_at(next_byte)
      !byte.in?(0x2f_u8, 0x3d_u8, 0x09_u8, 0x0a_u8, 0x0b_u8, 0x0c_u8, 0x0d_u8, 0x20_u8)
    end

    private def command_shorthand_argument_ahead? : Bool
      offset = 1
      while item = @session.raw_item_at(offset)
        if trivia = item.as?(ParseTrivia)
          if trivia.kind.horizontal_space? || trivia.kind.comment?
            offset += 1
            next
          end
        end
        break
      end

      amp = @session.raw_item_at(offset).as?(ParseToken)
      return false unless amp && amp.kind.bitwise_and? && @session.revision.byte_at(amp.span.start_byte) == '&'.ord.to_u8
      dot = @session.raw_item_at(offset + 1).as?(ParseToken)
      !!(dot && dot.kind.dot? && amp.span.end_byte == dot.span.start_byte &&
        @session.revision.byte_at(dot.span.start_byte) == '.'.ord.to_u8)
    end

    private def command_block_argument_ahead? : Bool
      offset = 1
      while item = @session.raw_item_at(offset)
        if trivia = item.as?(ParseTrivia)
          if trivia.kind.horizontal_space? || trivia.kind.comment?
            offset += 1
            next
          end
        end
        break
      end

      amp = @session.raw_item_at(offset).as?(ParseToken)
      return false unless amp && amp.kind.bitwise_and? &&
                          @session.revision.byte_at(amp.span.start_byte) == '&'.ord.to_u8
      next_item = @session.raw_item_at(offset + 1)
      return false unless next_item && !next_item.as?(ParseTrivia) &&
                          next_item.span.start_byte == amp.span.end_byte && amp.span.end_byte < @session.revision.byte_size &&
                          !@session.revision.byte_at(amp.span.end_byte).in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8)
      following = next_item.as?(ParseToken)
      !(following && following.kind.dot? && @session.revision.byte_at(following.span.start_byte) == '.'.ord.to_u8)
    end

    private def block_argument_marker_at_argument_start? : Bool
      amp = @session.current_token
      return false unless amp && amp.kind.bitwise_and? && @session.revision.byte_at(amp.span.start_byte) == '&'.ord.to_u8
      next_item = @session.raw_item_at(1)
      return false unless next_item && !next_item.as?(ParseTrivia) &&
                          next_item.span.start_byte == amp.span.end_byte && amp.span.end_byte < @session.revision.byte_size &&
                          !@session.revision.byte_at(amp.span.end_byte).in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8)
      following = next_item.as?(ParseToken)
      !(following && following.kind.dot? && @session.revision.byte_at(following.span.start_byte) == '.'.ord.to_u8)
    end

    private def pointer_of_parenthesized_ahead?(keyword : ParseToken) : Bool
      revision = @session.revision
      opening = SyntaxSourceLayout.new(revision).skip_horizontal_only(keyword.span.end_byte, revision.byte_size)
      !!(opening && opening < revision.byte_size && revision.byte_at(opening) == '('.ord.to_u8)
    end
  end
end
