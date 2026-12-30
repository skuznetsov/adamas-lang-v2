module AdamasV2
  # Stable public parser facade. Invalid UTF-8 remains a whole-source gate;
  # valid input is scanned on demand through a private ID-free event cursor.
  class Parser
    @revision : SourceRevision
    @budget : ParseBudget

    def initialize(
      @revision : SourceRevision,
      @budget : ParseBudget = ParseBudget.new,
      *,
      @language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
    )
    end

    def parse : ParseResult
      begin
        unless @revision.valid_utf8?
          invalid = Lexer.new(@revision).lex.invalid_encoding
          if invalid
            raise ParserAbort.new(
              ParseStatus::Rejected,
              ParseIssue.new(ParseIssueCode::InvalidEncoding, invalid.diagnostic.message, invalid.diagnostic.offending_range)
            )
          else
            raise ParserAbort.new(
              ParseStatus::Rejected,
              ParseIssue.new(ParseIssueCode::InvalidEncoding, "source is not valid UTF-8", RawByteRange.new(@revision, 0_i64, @revision.byte_size))
            )
          end
        end

        session = ParseSession.new(@revision, @budget, @language_profile)
        tree = ParserRun.new(session).parse
        ParseResult.new(@revision, ParseStatus::Complete, nil, tree, language_profile: @language_profile)
      rescue abort : ParserAbort
        ParseResult.new(@revision, abort.status, abort.issue, nil, language_profile: @language_profile)
      end
    end
  end

  private class ParserRun
    @session : ParseSession
    @statement_body_parser : StatementBodyParser
    @nominal_parser : NominalDeclarationParser
    @expressions : ExpressionParser
    @macro_declarations : MacroDeclarationParser
    @method_parser : MethodParser
    @function_definition_parser : FunctionDefinitionParser
    @lib_definitions : LibDefinitionParser
    @prefix_conditionals : PrefixConditionalParser
    @prefix_loops : PrefixLoopParser
    @control_flow : ControlFlowParser
    @case_parser : CaseParser

    def initialize(@session : ParseSession)
      @statement_body_parser = StatementBodyParser.new(@session)
      proc_body_statements = ->(context : StatementContext, slot : StatementSlot) { parse_statement(context, slot) }
      @prefix_conditionals = PrefixConditionalParser.new(@session)
      @prefix_loops = PrefixLoopParser.new(@session)
      scalar_control_expression = ->(token : ParseToken, context : StatementContext, slot : StatementSlot?, expression_parse_context : ExpressionParseContext) do
        if (token.kind.keyword? && token.value == "case") ||
           (token.kind.identifier? && token.value == "match" && @session.language_profile.experimental_adamas?)
          parse_case_statement(token, context, @session.loop_transfer_case_expression_authorized?, expression_parse_context)
        elsif token.kind.keyword? && token.value.in?("if", "unless")
          parse_prefix_conditional_expression(token, context, slot, proc_body_statements, expression_parse_context)
        elsif token.kind.keyword? && token.value.in?("while", "until") &&
              (context.top_level? || context.nominal_body? || context.function_body? || context.method_body? || context.control_body?)
          parse_while(token, context, expression_parse_context)
        else
          nil
        end
      end
      @expressions = ExpressionParser.new(@session, proc_body_statements, scalar_control_expression)
      @nominal_parser = NominalDeclarationParser.new(
        @session,
        @expressions,
        ->(context : StatementContext, slot : StatementSlot) do
          visibility_slot = if slot == StatementSlot::DirectVisibilityMethodBody
                              StatementSlot::DirectVisibilityMethodBody
                            else
                              StatementSlot::Disabled
                            end
          parse_statement(context, visibility_slot, false, true)
        end,
        ->(context : StatementContext, slot : StatementSlot) do
          receiver_slot = if slot == StatementSlot::DirectReceiverMethodBody
                            StatementSlot::DirectReceiverMethodBody
                          else
                            StatementSlot::Disabled
                          end
          parse_statement(context, receiver_slot, false, true, true)
        end,
        proc_body_statements
      )
      @lib_definitions = LibDefinitionParser.new(@session, @expressions, @nominal_parser, proc_body_statements)
      macro_templates = MacroTemplateParser.new(@session, @expressions, proc_body_statements)
      @expressions.macro_template_control_parser = ->(opening : ParseToken, context : StatementContext, expression_context : ExpressionParseContext) do
        macro_templates.parse_standalone_control(opening, context, expression_context)
      end
      @macro_declarations = MacroDeclarationParser.new(@session, @expressions, macro_templates)
      @method_parser = MethodParser.new(@session, @expressions)
      @function_definition_parser = FunctionDefinitionParser.new(
        @session,
        @expressions,
        ->(body_slot : StatementSlot) { parse_function_body(body_slot) }
      )
      @control_flow = ControlFlowParser.new(@session, @prefix_conditionals, @prefix_loops)
      @case_parser = CaseParser.new(@session)
    end

    def parse : SyntaxTree
      root = parse_file
      begin
        @session.finish(root)
      rescue error : ParenthesizedSuperOwnershipError
        @session.unsupported(error.span, error.message || "super Call is outside the admitted singleton nominal MethodBody")
      rescue error : AdamasTypeBinderNameError
        @session.reject(error.span, ParseIssueCode::UnexpectedToken, error.message.not_nil!)
      rescue error : AdamasFailureReturnOwnerError
        @session.reject(error.span, ParseIssueCode::UnexpectedToken, error.message.not_nil!)
      end
    end

    private def parse_file : NodeRef
      statements = [] of NodeRef

      loop do
        statement = @session.with_empty_typed_hash_preflight do
          skip_separators(StatementContext::TopLevel)
          if @session.expression_start_item(StatementContext::TopLevel)
            parse_statement(StatementContext::TopLevel, StatementSlot::TopLevel)
          else
            nil
          end
        end
        break unless statement
        statements << statement

        skip_horizontal_and_comments
        case item = current_item
        when nil
          break
        when ParseTrivia
          if item.kind.newline?
            # The next statement start is classified by the next scoped preflight.
          else
            unsupported(item.span, "unexpected trivia after expression")
          end
        when ParseToken
          if item.kind.semicolon?
            consume_item
            # The next statement start is classified by the next scoped preflight.
          elsif item.kind.right_paren?
            reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected ')' outside a grouped expression")
          elsif item.kind.keyword? && item.value.in?("end", "then", "else", "elsif")
            reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{item.value}")
          elsif item.kind.macro_control_open? && unexpected_macro_control_close_after?
            reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected macro template closing control")
          else
            unsupported(item.span, "valid same-line syntax is outside the parser slice")
          end
        else
          unsupported(item.span, "source item is outside the parser slice")
        end
      end

      if statements.empty?
        zero = @session.source_span(0_i64, 0_i64)
        @session.append(SyntaxNodeKind::Nop, zero)
      elsif statements.size == 1
        statements.first
      else
        first_span = @session.span_for(statements.first)
        last_span = @session.span_for(statements.last)
        span = source_span(first_span.start_byte, last_span.end_byte)
        @session.append(SyntaxNodeKind::Expressions, span, children: statements)
      end
    end

    private def parse_statement(
      context : StatementContext,
      slot : StatementSlot,
      allow_specialized_assignments : Bool = true,
      allow_instance_variable_assignments : Bool? = nil,
      allow_class_variable_op_assignments : Bool? = nil,
    ) : NodeRef
      @session.with_multi_assignment_statement_route(context, slot) do
        if context.method_body?
          @session.with_empty_typed_hash_preflight do
            parse_statement_inner(
              context,
              slot,
              allow_specialized_assignments,
              allow_instance_variable_assignments,
              allow_class_variable_op_assignments
            )
          end
        else
          parse_statement_inner(
            context,
            slot,
            allow_specialized_assignments,
            allow_instance_variable_assignments,
            allow_class_variable_op_assignments
          )
        end
      end
    end

    private def parse_statement_inner(
      context : StatementContext,
      slot : StatementSlot,
      allow_specialized_assignments : Bool,
      allow_instance_variable_assignments : Bool?,
      allow_class_variable_op_assignments : Bool?,
    ) : NodeRef
      skip_horizontal_and_comments
      item = @session.expression_start_item(context)
      if item.is_a?(ParseStringOpen) || item.is_a?(ParseRegexOpen)
        if !context.method_body? &&
           (context.top_level? || context.control_body? || context.function_body?)
          return parse_non_method_statement_expression(context, allow_specialized_assignments, slot)
        end
        return parse_expression(
          context,
          allow_specialized_assignments,
          true,
          allow_instance_variable_assignments,
          allow_class_variable_op_assignments,
          statement_slot: slot
        )
      end
      unless token = item.as?(ParseToken)
        if item
          if item.is_a?(ParseTrivia) && item.kind.newline?
            reject(item.span, ParseIssueCode::ExpectedExpression, "expected an expression")
          else
            unsupported(item.span, "statement form is outside the parser slice")
          end
        end
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected an expression")
      end

      if token.kind.right_paren? || (token.kind.keyword? && token.value.in?("end", "then", "else", "elsif"))
        reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected token #{token.value}")
      end

      if @session.language_profile.experimental_adamas? && token.kind.identifier? && token.value == "fail"
        if failure = parse_failure_return(token, context)
          return failure
        end
      end

      if context.method_body? && token.kind.keyword? && token.value.in?("if", "unless")
        return parse_expression(
          context,
          allow_specialized_assignments,
          true,
          allow_instance_variable_assignments,
          allow_class_variable_op_assignments,
          statement_slot: slot
        )
      end

      if context.method_body? && token.kind.keyword? && token.value.in?("while", "until")
        return @control_flow.parse_statement(
          token,
          context,
          slot,
          control_body_statement_continuation,
          method_if_condition_continuation,
          method_while_condition_continuation
        )
      end

      if token.kind.keyword? && token.value == "alias"
        return @nominal_parser.parse_type_alias(token, context)
      end

      if token.kind.keyword? && token.value == "macro"
        if context.top_level? || context.nominal_body?
          return @macro_declarations.parse(token, context)
        end
        unsupported(token.span, "macro declarations are admitted only at the root or in nominal bodies")
      end

      if context.top_level? && @session.language_profile.experimental_adamas? &&
         (candidate = @session.contextual_keyword_after?(token, "async", "def"))
        @session.consume_item
        @session.skip_horizontal_space
        return @function_definition_parser.parse(candidate, context, async_prefix: token)
      end

      if @session.language_profile.experimental_adamas? && token.kind.identifier? && token.value == "export"
        if async_definition = @session.contextual_async_def_after_export?(token)
          async_prefix, definition_keyword = async_definition
          @session.consume_item
          @session.skip_horizontal_space
          @session.consume_item
          @session.skip_horizontal_space
          return @function_definition_parser.parse(
            definition_keyword,
            context,
            async_prefix: async_prefix,
            export_prefix: token
          )
        end

        exported_keyword = nil.as(ParseToken?)
        {"def", "alias", "struct", "enum"}.each do |keyword|
          if candidate = @session.contextual_keyword_after?(token, "export", keyword)
            exported_keyword = candidate
            break
          end
        end
        if candidate = exported_keyword
          @session.consume_item
          @session.skip_horizontal_space
          if candidate.value == "def"
            return @function_definition_parser.parse(candidate, context, export_prefix: token)
          end
          return @nominal_parser.parse_export_statement(token, candidate, context, statement_continuation)
        end
      end

      if @session.language_profile.experimental_adamas? &&
         (candidate_item = @session.contextual_string_after?(token, "import"))
        candidate = candidate_item.as?(ParseToken)
        if candidate
          if context.top_level?
            return parse_require(token, "import")
          end
          unsupported(token.span, "import directives are admitted only as direct root statements")
        end
        if string_open = candidate_item.as?(ParseStringOpen)
          unsupported(string_open.span, "import requires one plain string path")
        end
      end

      if token.kind.keyword? && token.value == "def"
        return @function_definition_parser.parse(token, context)
      end

      if token.kind.keyword? && token.value == "fun" && context.top_level? &&
         @session.language_profile.experimental_adamas?
        return @function_definition_parser.parse(token, context, root_c_export: true)
      end

      if token.kind.keyword? && token.value == "lib"
        return @lib_definitions.parse(token, context)
      end

      if token.kind.keyword? && token.value.in?("module", "class", "struct", "enum")
        return @nominal_parser.parse_statement(token, context, statement_continuation)
      end

      if token.kind.keyword? && token.value == "abstract"
        return @nominal_parser.parse_abstract_declaration(token, context, statement_continuation)
      end

      if token.kind.keyword? && token.value.in?("private", "protected")
        return @nominal_parser.parse_visibility_modifier(token, context, statement_continuation)
      end

      if token.kind.keyword? && token.value == "require"
        return parse_require(token) if context.top_level?
        unsupported(token.span, "nested require is outside the parser slice")
      end

      class_variable_op_assignments = if allow_class_variable_op_assignments.nil?
                                        allow_specialized_assignments
                                      else
                                        allow_class_variable_op_assignments.not_nil!
                                      end

      instance_variable_assignments = if allow_instance_variable_assignments.nil?
                                        allow_specialized_assignments
                                      else
                                        allow_instance_variable_assignments.not_nil!
                                      end
      assignment_rhs_expression = if context.method_body?
                                    method_statement_expression_continuation(
                                      allow_specialized_assignments,
                                      true,
                                      instance_variable_assignments,
                                      class_variable_op_assignments
                                    )
                                  end
      if !context.method_body? &&
         (context.top_level? || context.control_body? || context.function_body?)
        return parse_non_method_statement_expression(context, allow_specialized_assignments, slot)
      end
      expression = parse_expression(
        context,
        allow_specialized_assignments,
        true,
        instance_variable_assignments,
        class_variable_op_assignments,
        statement_slot: slot,
        root_local_assignment_rhs: statement_assignment_rhs(
          allow_specialized_assignments,
          allow_class_variable_op_assignments: class_variable_op_assignments,
          statement_slot: slot,
          rhs_expression: assignment_rhs_expression
        )
      )
      expression
    end

    private def parse_failure_return(keyword : ParseToken, context : StatementContext) : NodeRef?
      layout = SyntaxSourceLayout.new(@session.revision)
      arrow = @session.with_common_brace_fat_arrow_tokens do
        candidate = @session.peek_after_ignored(1).as?(ParseToken)
        if candidate && candidate.kind.fat_arrow? &&
           layout.skip_horizontal_only(keyword.span.end_byte, candidate.span.start_byte) == candidate.span.start_byte
          @session.consume_item
          @session.skip_horizontal_space
          @session.consume_item.as(ParseToken)
        end
      end
      return unless arrow

      @session.skip_horizontal_space
      start = @session.expression_start_item(context)
      token = start.as?(ParseToken)
      unless start && layout.skip_horizontal_only(arrow.span.end_byte, start.span.start_byte) == start.span.start_byte &&
             !start.is_a?(ParseTrivia) && !(token && (token.kind.semicolon? || token.kind.keyword? && token.value.in?("end", "else", "elsif")))
        reject(arrow.span, ParseIssueCode::ExpectedExpression, "expected a failure value after '=>' on the same line")
      end

      operand = @expressions.parse(context)
      value = @session.node_for(operand)
      unless ExpressionGrammar.ordinary_expression_kind?(value.kind)
        unsupported(value.span, "a failure statement requires a value expression")
      end
      modifier = @session.current_token
      if modifier && modifier.kind.keyword? && modifier.value.in?("if", "unless")
        unsupported(modifier.span, "'fail =>' cannot use postfix '#{modifier.value}'. Put the failure in a prefix '#{modifier.value}' body.")
      end
      @session.append(
        SyntaxNodeKind::FailureReturn,
        source_span(keyword.span.start_byte, value.span.end_byte),
        children: [operand],
      )
    end

    private def parse_non_method_statement_expression(
      context : StatementContext,
      allow_specialized_assignments : Bool,
      slot : StatementSlot,
    ) : NodeRef
      # Apply postfix control at the outer statement entry only. The nested
      # assignment RHS callback remains the raw expression grammar so a
      # conditional RHS stays inside its assignment.
      @control_flow.parse_expression(
        context,
        call_block_statement_expression_continuation(
          allow_specialized_assignments,
          true,
          false,
          false,
          slot
        ),
        expression_continuation,
        ->(condition_context : StatementContext) do
          @expressions.parse_condition_with_call_block(
            condition_context,
            statement_continuation,
            false,
            call_block_statement_context(condition_context)
          )
        end
      )
    end

    private def parse_require(keyword : ParseToken, spelling : String = "require") : NodeRef
      consume_item
      item = current_item
      unless item
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected a plain string after #{spelling}")
      end
      string = item.as?(ParseToken)
      unless string && string.kind.string_literal?
        reject(item.span, ParseIssueCode::UnexpectedToken, "expected a plain string after #{spelling}")
      end
      consume_item
      @session.register_module_import if spelling == "import"
      @session.append(
        SyntaxNodeKind::Require,
        source_span(keyword.span.start_byte, string.span.end_byte),
        value: string.value
      )
    end

    private def statement_assignment_rhs(
      allow_specialized_assignments : Bool,
      allow_call_block : Bool = true,
      allow_class_variable_op_assignments : Bool? = nil,
      statement_slot : StatementSlot = StatementSlot::Disabled,
      rhs_expression : ExpressionContinuation? = nil,
    ) : PlainAssignmentRhs
      ->(_assignment_target : PlainAssignmentTarget, _assignment : ParseToken, rhs_context : StatementContext) do
        if continuation = rhs_expression
          continuation.call(rhs_context)
        else
          parse_expression(
            rhs_context,
            allow_specialized_assignments,
            allow_call_block,
            allow_class_variable_op_assignments: allow_class_variable_op_assignments
          )
        end
      end
    end

    private def parse_expression(
      context : StatementContext,
      allow_specialized_assignments : Bool = true,
      allow_call_block : Bool = true,
      allow_instance_variable_assignments : Bool? = nil,
      allow_class_variable_op_assignments : Bool? = nil,
      statement_slot : StatementSlot? = nil,
      root_local_assignment_rhs : PlainAssignmentRhs? = nil,
      suppress_postfix_for_root_local_assignment : Bool = false,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : NodeRef
      # Proc bodies share ExpressionParser's source-owned atom, suffix, and
      # arithmetic rules. The Proc-body owner validator narrows the resulting
      # tree before publication, while this keeps command calls and scoped
      # operators from acquiring a duplicate grammar here.
      if context.proc_body?
        return @expressions.parse_statement(
          context,
          statement_continuation,
          allow_specialized_assignments,
          allow_call_block,
          allow_class_variable_op_assignments: false,
          root_local_assignment_rhs: root_local_assignment_rhs,
          statement_slot: statement_slot,
          call_block_body_context: context,
          expression_parse_context: expression_parse_context
        )
      end

      if context.method_body?
        instance_variable_assignments = if allow_instance_variable_assignments.nil?
                                          allow_specialized_assignments
                                        else
                                          allow_instance_variable_assignments.not_nil!
                                        end
        class_variable_op_assignments = if allow_class_variable_op_assignments.nil?
                                          allow_specialized_assignments
                                        else
                                          allow_class_variable_op_assignments.not_nil!
                                        end
        return @control_flow.parse_expression(
          context,
          method_statement_expression_continuation(
            allow_specialized_assignments,
            allow_call_block,
            instance_variable_assignments,
            class_variable_op_assignments,
            statement_slot,
            root_local_assignment_rhs,
            expression_parse_context
          ),
          expression_continuation(expression_parse_context),
          method_call_block_condition_continuation(allow_call_block, expression_parse_context),
          suppress_postfix_for_root_local_assignment: suppress_postfix_for_root_local_assignment
        )
      end
      @expressions.parse(
        context,
        statement_slot: statement_slot,
        root_local_assignment_rhs: root_local_assignment_rhs,
        expression_parse_context: expression_parse_context
      )
    end

    private def expression_continuation(
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : ExpressionContinuation
      ->(context : StatementContext) do
        @expressions.parse(context, expression_parse_context: expression_parse_context)
      end
    end

    private def case_subject_continuation(
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : CaseSubjectContinuation
      ->(context : StatementContext) do
        if expression_parse_context.macro_names?
          parse_expression(
            context,
            false,
            false,
            root_local_assignment_rhs: statement_assignment_rhs(
              false,
              false,
              rhs_expression: expression_continuation(expression_parse_context)
            ),
            suppress_postfix_for_root_local_assignment: true,
            expression_parse_context: expression_parse_context
          )
        else
          parse_expression(
            context,
            false,
            false,
            root_local_assignment_rhs: statement_assignment_rhs(false, false),
            suppress_postfix_for_root_local_assignment: true
          )
        end
      end
    end

    private def case_condition_continuation(
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : ExpressionContinuation
      ->(context : StatementContext) do
        condition_parse_context = expression_parse_context.without_call_block_attachment
        @expressions.parse_when_condition(context, condition_parse_context)
      end
    end

    private def method_statement_expression_continuation(
      allow_specialized_assignments : Bool,
      allow_call_block : Bool,
      allow_instance_variable_assignments : Bool,
      allow_class_variable_op_assignments : Bool,
      statement_slot : StatementSlot? = nil,
      root_local_assignment_rhs : PlainAssignmentRhs? = nil,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : ExpressionContinuation
      # Nested callbacks retain the independently selected local, IVar, and
      # visibility-self ClassVariable policies.
      statements = method_statement_continuation(
        allow_specialized_assignments,
        allow_class_variable_op_assignments,
        allow_instance_variable_assignments
      )
      ->(context : StatementContext) do
        assignment_rhs_expression = ->(rhs_context : StatementContext) do
          method_statement_expression_continuation(
            allow_specialized_assignments,
            allow_call_block,
            allow_instance_variable_assignments,
            allow_class_variable_op_assignments,
            expression_parse_context: expression_parse_context
          ).call(rhs_context)
        end
        instance_variable_assignment_rhs = statement_assignment_rhs(
          allow_specialized_assignments,
          allow_call_block,
          allow_class_variable_op_assignments: allow_class_variable_op_assignments,
          rhs_expression: assignment_rhs_expression
        )
        @expressions.parse_statement(
          context,
          statements,
          allow_specialized_assignments,
          allow_call_block,
          allow_instance_variable_assignments,
          allow_class_variable_op_assignments,
          root_local_assignment_rhs: root_local_assignment_rhs,
          instance_variable_assignment_rhs: instance_variable_assignment_rhs,
          statement_slot: statement_slot,
          call_block_body_context: call_block_statement_context(context),
          expression_parse_context: expression_parse_context
        )
      end
    end

    private def call_block_statement_expression_continuation(
      allow_specialized_assignments : Bool,
      allow_call_block : Bool,
      allow_instance_variable_assignments : Bool,
      allow_class_variable_op_assignments : Bool,
      statement_slot : StatementSlot,
    ) : ExpressionContinuation
      ->(context : StatementContext) do
        nested_rhs = call_block_statement_expression_continuation(
          allow_specialized_assignments,
          allow_call_block,
          allow_instance_variable_assignments,
          allow_class_variable_op_assignments,
          statement_slot
        )
        @expressions.parse_statement(
          context,
          statement_continuation,
          allow_specialized_assignments,
          allow_call_block,
          allow_instance_variable_assignments,
          allow_class_variable_op_assignments,
          root_local_assignment_rhs: statement_assignment_rhs(
            allow_specialized_assignments,
            allow_call_block,
            allow_class_variable_op_assignments,
            statement_slot,
            nested_rhs
          ),
          statement_slot: statement_slot,
          call_block_body_context: call_block_statement_context(context)
        )
      end
    end

    private def call_block_statement_context(context : StatementContext) : StatementContext?
      return StatementContext::MethodBody if context.method_body?
      return StatementContext::FunctionBody if context.function_body?
      return StatementContext::ControlBody if context.top_level? || context.control_body?
      nil
    end

    private def method_call_block_condition_continuation(
      allow_call_block : Bool,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
      postfix_condition : Bool = true,
    ) : ExpressionContinuation
      # A newly admitted condition block is an expression-only slot. Do not
      # inherit method-level specialized or visibility assignment authority.
      statements = method_statement_continuation(false, false, false)
      ->(context : StatementContext) do
        @expressions.parse_condition_with_call_block(
          context,
          statements,
          allow_call_block,
          call_block_statement_context(context),
          enclosing_expression_context: expression_parse_context,
          postfix_condition: postfix_condition
        )
      end
    end

    private def method_if_condition_continuation(
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : ExpressionContinuation
      ->(context : StatementContext) do
        allow_call_block = !expression_parse_context.macro_names?
        # A block-if assignment initializes an ordinary local binding. It
        # does not inherit statement-slot permissions. A call block in its RHS
        # is still parsed as part of that condition expression.
        condition = @expressions.parse_condition_with_call_block(
          context,
          method_statement_continuation(false, false, false),
          allow_call_block,
          call_block_statement_context(context),
          enclosing_expression_context: expression_parse_context,
          root_local_assignment_rhs: statement_assignment_rhs(
            false,
            false,
            rhs_expression: method_call_block_condition_continuation(
              allow_call_block,
              expression_parse_context,
              postfix_condition: false
            )
          ),
          postfix_condition: false
        )
        reject_block_if_compound_assignment!(condition)
        condition
      end
    end

    private def method_while_condition_continuation(
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : ExpressionContinuation
      ->(context : StatementContext) do
        # Preserve the While condition's expression-only RHS grammar. In
        # particular, do not route it through Parser#parse_expression,
        # which adds statement-level postfix-control handling.
        condition_parse_context = expression_parse_context.without_call_block_attachment
        @expressions.parse(
          context,
          root_local_assignment_rhs: statement_assignment_rhs(
            false,
            false,
            rhs_expression: expression_continuation(condition_parse_context)
          ),
          expression_parse_context: condition_parse_context
        )
      end
    end

    private def reject_block_if_compound_assignment!(root : NodeRef) : Nil
      pending = [root]
      scheduled = Set(NodeRef).new
      scheduled << root
      while reference = pending.pop?
        node = @session.node_for(reference)

        if node.kind.op_assign?
          @session.unsupported(
            node.name_span || node.span,
            "compound assignment in a block-if condition is outside the admitted slice"
          )
        end

        if node.kind.call_with_block?
          # The call remains part of the condition expression; its Block is a
          # separate owner and cannot lend its statements to this scan.
          unless node.children.empty?
            child = node.children.first
            pending << child if scheduled.add?(child)
          end
        elsif !node.kind.in?(
                SyntaxNodeKind::Block,
                SyntaxNodeKind::ProcLiteral,
                SyntaxNodeKind::ProcLiteralArrow,
                SyntaxNodeKind::ProcLiteralParameter,
                SyntaxNodeKind::ProcLiteralBody,
                SyntaxNodeKind::If,
                SyntaxNodeKind::Unless,
                SyntaxNodeKind::While,
                SyntaxNodeKind::Until,
                SyntaxNodeKind::Case,
                SyntaxNodeKind::WhenArm,
                SyntaxNodeKind::WhenBody,
                SyntaxNodeKind::ElseArm,
                SyntaxNodeKind::ExceptionHandler,
                SyntaxNodeKind::RescueArm,
                SyntaxNodeKind::FunctionDef,
                SyntaxNodeKind::FunctionBody,
                SyntaxNodeKind::MethodDef,
                SyntaxNodeKind::MethodBody,
                SyntaxNodeKind::ModuleDef,
                SyntaxNodeKind::ClassDef,
                SyntaxNodeKind::EnumDef,
                SyntaxNodeKind::NominalBody,
                SyntaxNodeKind::EnumBody
              )
          node.children.reverse_each do |child|
            pending << child if scheduled.add?(child)
          end
        end
      end
    end

    private def method_statement_continuation(
      allow_specialized_assignments : Bool,
      allow_class_variable_op_assignments : Bool? = nil,
      allow_instance_variable_assignments : Bool? = nil,
    ) : StatementContinuation
      ->(context : StatementContext, slot : StatementSlot) do
        parse_statement(
          context,
          slot,
          allow_specialized_assignments,
          allow_instance_variable_assignments,
          allow_class_variable_op_assignments: allow_class_variable_op_assignments
        )
      end
    end

    private def statement_continuation : StatementContinuation
      ->(context : StatementContext, slot : StatementSlot) { parse_statement(context, slot) }
    end

    private def control_body_statement_continuation : StatementContinuation
      ->(context : StatementContext, slot : StatementSlot) { parse_statement(context, slot, false) }
    end

    private def parse_case_statement(
      token : ParseToken,
      context : StatementContext,
      loop_transfers_authorized : Bool,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : NodeRef
      @case_parser.parse(
        token,
        context,
        expression_parse_context.statement_continuation_or(statement_continuation),
        case_condition_continuation(expression_parse_context),
        case_subject_continuation(expression_parse_context),
        loop_transfers_authorized
      )
    end

    private def parse_prefix_conditional_expression(
      token : ParseToken,
      context : StatementContext,
      statement_slot : StatementSlot?,
      proc_body_statements : StatementContinuation,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : NodeRef
      body_slot = context.proc_body? ? StatementSlot::ProcLiteralBody : StatementSlot::ControlBody
      ordinary_statements = if context.proc_body?
                              proc_body_statements
                            elsif context.method_body?
                              control_body_statement_continuation
                            else
                              statement_continuation
                            end
      statements = expression_parse_context.statement_continuation_or(ordinary_statements)
      condition_expression = if context.method_body?
                               method_if_condition_continuation(expression_parse_context)
                             else
                               expression_continuation(expression_parse_context)
                             end
      loop_transfer_body_authorized = if context.method_body? && (slot = statement_slot)
                                        @session.loop_transfer_statement_authorized?(slot)
                                      else
                                        false
                                      end

      @prefix_conditionals.parse(
        token,
        context,
        loop_transfer_body_authorized,
        condition_expression,
        statements,
        context,
        body_slot,
        ->(stop_words : Array(String), body_statements : StatementContinuation, body_context : StatementContext, body_statement_slot : StatementSlot) do
          parse_control_body(stop_words, body_context, body_statements, body_statement_slot)
        end,
        -> { consume_control_separators(context) }
      )
    end

    private def parse_function_body(body_slot : StatementSlot) : NodeRef?
      body_sequence = @statement_body_parser.parse_until_exception_boundary(
        statement_continuation,
        "definition",
        StatementContext::MethodBody,
        body_slot
      )
      clauses = ExceptionClauseParser.new(@session)
      body = if clauses.clause_starts?(body_sequence)
               clauses.parse_implicit(body_sequence, statement_continuation, StatementContext::MethodBody)
             else
               body_node(body_sequence.statements)
             end
      body
    end

    private def parse_while(
      open : ParseToken,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext = ExpressionParseContext.new,
    ) : NodeRef
      body_context = context.function_body? ? StatementContext::FunctionBody : StatementContext::ControlBody
      statements = expression_parse_context.statement_continuation_or(statement_continuation)
      @prefix_loops.parse(
        open,
        context,
        body_context,
        StatementSlot::ControlBody,
        if context.method_body?
          method_while_condition_continuation(expression_parse_context)
        else
          expression_continuation(expression_parse_context)
        end,
        -> { consume_control_separators(body_context) },
        ->(parse_context : StatementContext, slot : StatementSlot) do
          parse_control_body(["end"], parse_context, statements, slot)
        end
      )
    end

    private def consume_control_separators(context : StatementContext) : Bool
      separated = false
      loop do
        skip_horizontal_and_comments
        item = @session.expression_start_item(context)
        case item
        when ParseTrivia
          if item.kind.newline?
            consume_item
            separated = true
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            consume_item
            separated = true
          else
            break
          end
        else
          break
        end
      end

      if token = @session.expression_start_item(context).as?(ParseToken)
        if token.kind.keyword? && token.value == "then"
          reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected keyword then")
        end
      end
      separated
    end

    private def parse_control_body(stop_words : Array(String), context : StatementContext) : Array(NodeRef)
      parse_control_body(stop_words, context, statement_continuation, StatementSlot::ControlBody)
    end

    private def parse_control_body(
      stop_words : Array(String),
      context : StatementContext,
      statements : StatementContinuation,
      slot : StatementSlot,
    ) : Array(NodeRef)
      skip_separators(context)
      @statement_body_parser.parse_control_sequence(
        stop_words,
        statements,
        context,
        slot,
        "unexpected trivia after control expression",
        "valid same-line control-body syntax is outside the parser slice",
        "control-body syntax is outside the parser slice"
      ) do
        skip_separators(context)
        true
      end
    end

    private def consume_control_end!(construct : String) : ParseToken
      token = current_token
      if token && token.kind.keyword? && token.value == "end"
        consume_item.as(ParseToken)
      elsif token
        reject(token.span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      else
        reject(eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      end
    end

    private def body_node(statements : Array(NodeRef)) : NodeRef?
      return nil if statements.empty?
      return statements.first if statements.size == 1

      first_span = @session.span_for(statements.first)
      last_span = @session.span_for(statements.last)
      @session.append(
        SyntaxNodeKind::Expressions,
        source_span(first_span.start_byte, last_span.end_byte),
        children: statements
      )
    end

    private def skip_separators(context : StatementContext) : Nil
      loop do
        skip_horizontal_and_comments
        item = @session.expression_start_item(context)
        case item
        when ParseTrivia
          if item.kind.newline?
            consume_item
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            consume_item
          else
            break
          end
        else
          break
        end
      end
      skip_horizontal_and_comments
    end

    private def current_item : ParseEvent?
      @session.current_item
    end

    private def current_token : ParseToken?
      @session.current_token
    end

    private def unexpected_macro_control_close_after? : Bool
      offset = 1
      while item = @session.raw_item_at(offset)
        case item
        when ParseTrivia
          if item.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment, TriviaKind::LineContinuation)
            offset += 1
          else
            return false
          end
        when ParseToken
          return item.kind.keyword? && item.value.in?("end", "else", "elsif")
        else
          return false
        end
      end
      false
    end

    private def consume_item : ParseEvent
      @session.consume_item
    end

    private def skip_horizontal_and_comments : Nil
      @session.skip_horizontal_and_comments
    end

    private def source_span(start_byte : Int64, end_byte : Int64) : SourceSpan
      @session.source_span(start_byte, end_byte)
    end

    private def eof_span : SourceSpan
      @session.eof_span
    end

    private def reject(range : SourceSpan | RawByteRange, code : ParseIssueCode, message : String) : NoReturn
      @session.reject(range, code, message)
    end

    private def unsupported(range : SourceSpan | RawByteRange, message : String) : NoReturn
      @session.unsupported(range, message)
    end
  end
end
