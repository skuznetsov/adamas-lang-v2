module AdamasV2
  # Stable public parser facade. Invalid UTF-8 remains a whole-source gate;
  # valid input is scanned on demand through a private ID-free event cursor.
  class Parser
    @revision : SourceRevision
    @budget : ParseBudget

    def initialize(@revision : SourceRevision, @budget : ParseBudget = ParseBudget.new)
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

        session = ParseSession.new(@revision, @budget)
        tree = ParserRun.new(session).parse
        ParseResult.new(@revision, ParseStatus::Complete, nil, tree)
      rescue abort : ParserAbort
        ParseResult.new(@revision, abort.status, abort.issue, nil)
      end
    end
  end

  private class ParserRun
    @session : ParseSession
    @nominal_parser : NominalDeclarationParser
    @top_level_path_receiver_call_parser : TopLevelPathReceiverCallParser
    @expressions : ExpressionParser
    @function_definition_parser : FunctionDefinitionParser
    @op_assignments : OpAssignmentParser
    @assignment_rhs_if_expressions : AssignmentRhsIfExpressionParser
    @typed_local_declaration_parser : TypedLocalDeclarationParser
    @ternary_parser : TernaryParser
    @control_flow : ControlFlowParser
    @begin_rescue_body_parser : BeginRescueBodyParser
    @case_parser : CaseParser
    @begin_rescue_parser : BeginRescueParser
    @begin_body_family_parser : BeginBodyFamilyParser
    @yield_statement_parser : YieldStatementParser

    def initialize(@session : ParseSession)
      @top_level_path_receiver_call_parser = TopLevelPathReceiverCallParser.new(@session)
      proc_body_statements = ->(context : StatementContext, slot : StatementSlot) { parse_statement(context, slot) }
      @expressions = ExpressionParser.new(
        @session,
        proc_body_statements
      )
      @function_definition_parser = FunctionDefinitionParser.new(@session, @expressions, -> { parse_function_body })
      @op_assignments = OpAssignmentParser.new(@session)
      @assignment_rhs_if_expressions = AssignmentRhsIfExpressionParser.new(@session, @expressions)
      @typed_local_declaration_parser = TypedLocalDeclarationParser.new(@session, @expressions)
      @ternary_parser = TernaryParser.new(@session)
      @control_flow = ControlFlowParser.new(@session)
      @case_parser = CaseParser.new(@session)
      @begin_rescue_parser = BeginRescueParser.new(@session)
      @yield_statement_parser = YieldStatementParser.new(@session)
      @nominal_parser = NominalDeclarationParser.new(
        @session,
        ->(context : StatementContext, slot : StatementSlot) do
          visibility_slot = if slot == StatementSlot::DirectVisibilityMethodBody
                              StatementSlot::DirectVisibilityMethodBody
                            else
                              StatementSlot::Disabled
                            end
          parse_statement(context, visibility_slot, false, true)
        end,
        ->(context : StatementContext, slot : StatementSlot) do
          receiver_slot = if slot == StatementSlot::VisibilitySelfCaseMethodBody
                            StatementSlot::VisibilitySelfCaseMethodBody
                          else
                            StatementSlot::Disabled
                          end
          parse_statement(context, receiver_slot, false, true, true)
        end,
        proc_body_statements
      )
      @begin_rescue_body_parser = BeginRescueBodyParser.new(@session, @control_flow)
      @begin_body_family_parser = BeginBodyFamilyParser.new(
        @session,
        @begin_rescue_parser,
        @begin_rescue_body_parser
      )
    end

    def parse : SyntaxTree
      root = parse_file
      begin
        @session.finish(root)
      rescue error : ParenthesizedSuperOwnershipError
        @session.unsupported(error.span, error.message || "super Call is outside the admitted singleton nominal MethodBody")
      end
    end

    private def parse_file : NodeRef
      statements = [] of NodeRef
      skip_separators

      while current_item
        statements << parse_statement(StatementContext::TopLevel, StatementSlot::TopLevel)
        skip_horizontal_and_comments
        case item = current_item
        when nil
          break
        when ParseTrivia
          if item.kind.newline?
            skip_separators
          else
            unsupported(item.span, "unexpected trivia after expression")
          end
        when ParseToken
          if item.kind.semicolon?
            consume_item
            skip_separators
          elsif item.kind.right_paren?
            reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected ')' outside a grouped expression")
          elsif item.kind.keyword? && item.value.in?("end", "then", "else", "elsif")
            reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{item.value}")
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
      allow_index_write_statement : Bool = false,
    ) : NodeRef
      direct_range_statement = context.method_body? && @session.exclusive_index_range_direct_statement?
      parse = -> {
        if context.method_body?
          @session.with_empty_typed_hash_preflight do
            parse_statement_inner(
              context,
              slot,
              allow_specialized_assignments,
              allow_instance_variable_assignments,
              allow_class_variable_op_assignments,
              allow_index_write_statement
            )
          end
        else
          parse_statement_inner(
            context,
            slot,
            allow_specialized_assignments,
            allow_instance_variable_assignments,
            allow_class_variable_op_assignments,
            allow_index_write_statement
          )
        end
      }
      statement = if direct_range_statement
                    @session.with_exclusive_index_range_direct_statement { parse.call }
                  else
                    parse.call
                  end
      if direct_range_statement
        @expressions.validate_statement_root!(statement)
        node = @session.node_for(statement)
        if node.kind.assign? && node.children.size == 2
          target = @session.node_for(node.children[0])
          if target.kind.var?
            if name = target.name
              @session.bind_exclusive_index_range_direct_local(name)
            end
          end
        end
      end
      statement
    end

    private def parse_statement_inner(
      context : StatementContext,
      slot : StatementSlot,
      allow_specialized_assignments : Bool,
      allow_instance_variable_assignments : Bool?,
      allow_class_variable_op_assignments : Bool?,
      allow_index_write_statement : Bool,
    ) : NodeRef
      skip_horizontal_and_comments
      item = @session.expression_start_item(context)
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

      if token.kind.keyword? && token.value == "super"
        unless context.method_body? && slot == StatementSlot::DirectMethodBody
          unsupported(token.span, "super is admitted only as a direct nominal method-body statement")
        end
        opening = @session.peek_after_ignored(1).as?(ParseToken)
        unless opening && opening.kind.left_paren? &&
               SyntaxSourceLayout.new(@session.revision).skip_horizontal_only(token.span.end_byte, opening.span.start_byte) == opening.span.start_byte
          unsupported(token.span, "only parenthesized super calls with a horizontal name-to-parenthesis gap are admitted")
        end
        return parse_direct_call(token, context)
      end

      if token.kind.keyword? && token.value == "yield"
        direct_method_yield = slot.in?(StatementSlot::DirectMethodBody, StatementSlot::DirectVisibilityMethodBody) &&
                              @session.loop_transfer_statement_authorized?(slot)
        begin_body_yield = slot == StatementSlot::BeginEnsureBody
        unless context.method_body? && @session.loop_transfer_method_host? &&
               (direct_method_yield || begin_body_yield)
          unsupported(token.span, "bare yield is outside an admitted direct method statement")
        end
        return @yield_statement_parser.parse(token)
      end

      if token.kind.keyword? && token.value == "begin"
        unless context.method_body? && slot.in?(StatementSlot::DirectMethodBody, StatementSlot::DirectVisibilityMethodBody) &&
               @session.loop_transfer_method_host? && @session.loop_transfer_statement_authorized?(slot)
          unsupported(token.span, "Begin ensure/rescue is outside an admitted direct MethodBody statement")
        end
        entry = BeginRescueEntry.new(BeginRescueEntryKind::DirectMethodBody, token.span.start_byte, token.span.start_byte, slot)
        return @begin_body_family_parser.parse(
          token,
          entry,
          statement_continuation,
          begin_rescue_protected_expression_continuation,
          begin_rescue_return_continuation
        )
      end

      if context.method_body? && token.kind.keyword? && token.value.in?("if", "unless", "while", "return", "break", "next")
        if slot == StatementSlot::BeginEnsureBody
          unsupported(token.span, "control statements are outside the direct Begin/ensure body slice")
        end
        return @control_flow.parse_statement(
          token,
          context,
          slot,
          expression_continuation,
          control_body_statement_continuation,
          method_call_block_condition_continuation(true),
          method_if_condition_continuation,
          method_while_condition_continuation
        )
      end

      if token.kind.keyword? && token.value == "case"
        unless context.method_body? && slot.in?(StatementSlot::DirectMethodBody, StatementSlot::DirectVisibilityMethodBody,
                 StatementSlot::CaseArmBody, StatementSlot::VisibilityCaseArmBody, StatementSlot::CaseControlThenBody,
                 StatementSlot::WhileBody,
                 StatementSlot::DirectSelfCaseMethodBody, StatementSlot::DirectSelfCaseArmBody,
                 StatementSlot::VisibilitySelfCaseMethodBody, StatementSlot::VisibilitySelfCaseArmBody)
          @session.unsupported(token.span, "case statements are outside the admitted statement slots")
        end
        return parse_case_statement(token, context, slot)
      end

      if token.kind.keyword? && token.value == "def"
        return @function_definition_parser.parse(token, context)
      end

      if token.kind.keyword? && token.value.in?("module", "class", "struct", "enum")
        return @nominal_parser.parse_statement(token, context, statement_continuation)
      end

      if token.kind.keyword? && token.value == "abstract"
        return @nominal_parser.parse_abstract_class(token, context, statement_continuation)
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

      if typed_local_declaration_ahead?(token, context, slot)
        return parse_body_expression_slot(context, slot) do
          @typed_local_declaration_parser.parse(token, context) do |initializer_context|
            parse_expression(initializer_context)
          end
        end
      end

      if assignment_ahead?(token)
        call_block_body_brace_grant = if context.method_body? && slot.call_block_body?
                                        if enclosing_block_start = @session.current_call_block_body_opening_start?
                                          CallBlockBodyAssignmentBraceGrant.new(token.span.start_byte, enclosing_block_start)
                                        end
                                      end
        assignment_rhs_if_keyword = if !token.value.ends_with?('?') && !token.value.ends_with?('!')
                                      assignment_rhs_if_ahead?(token)
                                    end
        assignment_rhs_if_grant : AssignmentRhsIfGrant? = nil
        if context.method_body? &&
           slot.in?(StatementSlot::DirectSelfCaseMethodBody, StatementSlot::DirectSelfCaseArmBody) &&
           !token.value.ends_with?('?') && !token.value.ends_with?('!')
          if method_start = @session.assignment_rhs_if_method_start_byte
            if rhs_if = assignment_rhs_if_keyword
              assignment_rhs_if_grant = AssignmentRhsIfGrant.new(
                method_start,
                token.span.start_byte,
                token.value,
                rhs_if.span.start_byte
              )
            end
          end
        end
        parse_body_expression_slot(context, slot) do
          parse_assignment(
            token,
            context,
            allow_specialized_assignments,
            allow_class_variable_op_assignments: class_variable_op_assignments,
            call_block_body_brace_grant: call_block_body_brace_grant,
            assignment_rhs_if_grant: assignment_rhs_if_grant,
            statement_slot: slot
          )
        end
      else
        instance_variable_assignments = if allow_instance_variable_assignments.nil?
                                          allow_specialized_assignments
                                        else
                                          allow_instance_variable_assignments.not_nil!
                                        end
        index_write_grant = if context.method_body? &&
                               (slot.direct_method_body? || (slot.call_block_body? && allow_index_write_statement))
                              IndexWriteStatementGrant.new(token.span.start_byte, slot.direct_method_body?)
                            else
                              nil
                            end
        direct_method_body_call_block_grant = if context.method_body? &&
                                                 (slot.direct_method_body? || slot == StatementSlot::DirectVisibilityMethodBody)
                                                DirectMethodBodyCallBlockGrant.new(token.span.start_byte)
                                              else
                                                nil
                                              end
        method_body_brace_call_block_grant = if context.method_body? &&
                                                (slot.direct_method_body? || slot == StatementSlot::DirectVisibilityMethodBody)
                                               MethodBodyBraceCallBlockGrant.new(token.span.start_byte)
                                             else
                                               nil
                                             end
        proc_body_brace_call_block_grant = if context.proc_body? && slot == StatementSlot::ProcLiteralBody
                                             ProcBodyBraceCallBlockGrant.new(token.span.start_byte)
                                           end
        expression = if grant = proc_body_brace_call_block_grant
                       @session.with_brace_call_block_tokens do
                         parsed_expression = parse_body_expression_slot(context, slot) do
                           parse_expression(
                             context,
                             allow_specialized_assignments,
                             true,
                             instance_variable_assignments,
                             class_variable_op_assignments,
                             allow_top_level_path_receiver_call: context.top_level? && slot.top_level?,
                             index_write_grant: index_write_grant,
                             direct_method_body_call_block_grant: direct_method_body_call_block_grant
                           )
                         end
                         @expressions.attach_proc_body_brace_call_block(parsed_expression, context, grant)
                       end
                     elsif grant = method_body_brace_call_block_grant
                       @session.with_brace_call_block_tokens do
                         parsed_expression = parse_body_expression_slot(context, slot) do
                           parse_expression(
                             context,
                             allow_specialized_assignments,
                             true,
                             instance_variable_assignments,
                             class_variable_op_assignments,
                             allow_top_level_path_receiver_call: context.top_level? && slot.top_level?,
                             index_write_grant: index_write_grant,
                             direct_method_body_call_block_grant: direct_method_body_call_block_grant
                           )
                         end
                         @expressions.attach_method_body_brace_call_block(parsed_expression, context, grant)
                       end
                     else
                       parse_body_expression_slot(context, slot) do
                         parse_expression(
                           context,
                           allow_specialized_assignments,
                           true,
                           instance_variable_assignments,
                           class_variable_op_assignments,
                           allow_top_level_path_receiver_call: context.top_level? && slot.top_level?,
                           index_write_grant: index_write_grant,
                           direct_method_body_call_block_grant: direct_method_body_call_block_grant
                         )
                       end
                     end
        if context.method_body? && slot.call_block_body? && @session.empty_typed_array_expression?(expression)
          @session.unsupported(@session.span_for(expression), "empty typed arrays are outside CallBlockBody expression slots")
        end
        expression
      end
    end

    private def parse_body_expression_slot(context : StatementContext, slot : StatementSlot, &block : -> NodeRef) : NodeRef
      if context.method_body? && slot.direct_method_body?
        @session.with_receiver_shorthand_context { yield }
      else
        yield
      end
    end

    private def parse_require(keyword : ParseToken) : NodeRef
      consume_item
      item = current_item
      unless item
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected a plain string after require")
      end
      string = item.as?(ParseToken)
      unless string && string.kind.string_literal?
        reject(item.span, ParseIssueCode::UnexpectedToken, "expected a plain string after require")
      end
      consume_item
      @session.append(
        SyntaxNodeKind::Require,
        source_span(keyword.span.start_byte, string.span.end_byte),
        value: string.value
      )
    end

    private def typed_local_declaration_ahead?(
      target : ParseToken,
      context : StatementContext,
      slot : StatementSlot,
    ) : Bool
      return false unless context.method_body? && slot.in?(StatementSlot::DirectMethodBody, StatementSlot::DirectVisibilityMethodBody)
      return false unless target.kind.identifier?

      @session.with_scan_decision(LexScanDecision::TypeColon) do
        following = @session.peek_after_ignored(1)
        following.is_a?(ParseToken) && following.kind.colon?
      end
    end

    private def assignment_ahead?(target : ParseToken) : Bool
      return false unless target.kind.in?(LexTokenKind::Identifier, LexTokenKind::Underscore)

      following_item = @session.peek_after_ignored(1)
      following_item.is_a?(ParseToken) && following_item.kind.assign?
    end

    # A grant is minted only if the actual direct-statement token sequence is
    # `local = if`, with only the same horizontal-space/comment trivia that
    # the assignment parser already skips. Newlines and unsupported scan
    # events remain outside this value-expression corridor.
    private def assignment_rhs_if_ahead?(target : ParseToken) : ParseToken?
      return nil unless target.kind.identifier?

      offset = 0
      significant = 0
      loop do
        item = @session.raw_item_at(offset)
        return nil unless item

        case item
        when ParseTrivia
          return nil unless item.kind.horizontal_space? || item.kind.comment?
        when ParseToken
          case significant
          when 0
            return nil unless item.same_occurrence?(target)
          when 1
            return nil unless item.kind.assign?
          when 2
            return item if item.kind.keyword? && item.value == "if"
            return nil
          else
            return nil
          end
          significant += 1
        else
          return nil
        end

        offset += 1
      end
    end

    private def parse_assignment(
      target : ParseToken,
      context : StatementContext,
      allow_specialized_assignments : Bool,
      allow_call_block : Bool = true,
      allow_class_variable_op_assignments : Bool? = nil,
      call_block_body_brace_grant : CallBlockBodyAssignmentBraceGrant? = nil,
      assignment_rhs_if_grant : AssignmentRhsIfGrant? = nil,
      statement_slot : StatementSlot = StatementSlot::Disabled,
      rhs_expression : ExpressionContinuation? = nil,
    ) : NodeRef
      assign = @session.peek_after_ignored(1).as?(ParseToken) || reject(target.span, ParseIssueCode::UnexpectedToken, "expected '='")
      unless assign.kind.assign?
        reject(target.span, ParseIssueCode::UnexpectedToken, "expected '='")
      end

      if target.kind.underscore?
        unsupported(target.span, "discard assignment is outside the parser slice")
      end
      if target.value.ends_with?('?') || target.value.ends_with?('!')
        reject(assign.span, ParseIssueCode::InvalidAssignmentTarget, "suffix method names cannot be assignment targets")
      end

      consume_item # assignment target
      skip_horizontal_and_comments
      consume_item # '='

      previous = @session.binding_state(target.value)
      if previous.nil?
        @session.begin_binding(target.value)
      elsif previous.initializing?
        reject(target.span, ParseIssueCode::SelfInitialization, "#{target.value} is still initializing")
      end

      skip_horizontal_and_comments
      if current_item.as?(ParseTrivia).try(&.kind.newline?)
        item = current_item.as(ParseTrivia)
        unsupported(item.span, "line continuation after '=' is outside the parser slice")
      end
      if current_item.nil?
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
      end
      proc_body_brace_call_block_grant = if context.proc_body? && statement_slot == StatementSlot::ProcLiteralBody
                                           rhs = current_token || reject(eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
                                           ProcBodyBraceCallBlockGrant.new(rhs.span.start_byte)
                                         end

      if begin_token = current_token
        if begin_token.kind.keyword? && begin_token.value == "begin"
          opening = @session.current_call_block_body_opening_start?
          proc_body = context.proc_body? && statement_slot == StatementSlot::ProcLiteralBody
          callback_body = context.method_body? && statement_slot == StatementSlot::CallBlockBody &&
                          @session.in_call_block_scope? && opening && @session.loop_transfer_method_host? &&
                          @session.loop_transfer_statement_authorized?(statement_slot)
          unless proc_body || callback_body
            unsupported(begin_token.span, "Begin/rescue assignment RHS requires a direct method-owned CallBlockBody statement")
          end

          entry = BeginRescueEntry.new(
            proc_body ? BeginRescueEntryKind::ProcAssignmentRhs : BeginRescueEntryKind::CallBlockAssignmentRhs,
            begin_token.span.start_byte,
            target.span.start_byte,
            statement_slot,
            target.value,
            proc_body ? nil : opening
          )
          value = @begin_rescue_parser.parse(
            begin_token,
            entry,
            begin_rescue_protected_expression_continuation,
            begin_rescue_return_continuation,
            expression_continuation
          )
          @session.bind(target.value)
          target_ref = @session.append(SyntaxNodeKind::Var, target.span, name: target.value)
          value_span = @session.span_for(value)
          span = source_span(target.span.start_byte, value_span.end_byte)
          return @session.append(SyntaxNodeKind::Assign, span, children: [target_ref, value])
        end
      end

      if context.method_body? && case_assignment_rhs_slot?(statement_slot) && target.kind.identifier?
        if case_token = current_token
          if case_token.kind.keyword? && case_token.value == "case"
            value = parse_case_statement(case_token, context, statement_slot)
            @session.bind(target.value)
            target_ref = @session.append(SyntaxNodeKind::Var, target.span, name: target.value)
            value_span = @session.span_for(value)
            span = source_span(target.span.start_byte, value_span.end_byte)
            return @session.append(SyntaxNodeKind::Assign, span, children: [target_ref, value])
          end
        end
      end

      if grant = call_block_body_brace_grant
        rhs_token = current_token
        if rhs_token
          grant.bind_rhs!(
            target.span.start_byte,
            @session.current_call_block_body_opening_start? || -1_i64,
            rhs_token.span.start_byte
          )
        end
      end

      value = if grant = assignment_rhs_if_grant
                @assignment_rhs_if_expressions.parse(grant, target.span.start_byte, target.value, context)
              elsif grant = call_block_body_brace_grant
                @session.with_brace_call_block_tokens do
                  expression = parse_expression(
                    context,
                    allow_specialized_assignments,
                    allow_call_block,
                    allow_class_variable_op_assignments: allow_class_variable_op_assignments
                  )
                  @expressions.attach_assignment_brace_call_block(expression, context, grant)
                end
              elsif grant = proc_body_brace_call_block_grant
                @session.with_brace_call_block_tokens do
                  expression = parse_expression(
                    context,
                    allow_specialized_assignments,
                    allow_call_block,
                    allow_class_variable_op_assignments: allow_class_variable_op_assignments
                  )
                  @expressions.attach_proc_body_brace_call_block(expression, context, grant)
                end
              else
                if continuation = rhs_expression
                  continuation.call(context)
                else
                  parse_expression(
                    context,
                    allow_specialized_assignments,
                    allow_call_block,
                    allow_class_variable_op_assignments: allow_class_variable_op_assignments
                  )
                end
              end
      @session.bind(target.value)
      target_ref = @session.append(SyntaxNodeKind::Var, target.span, name: target.value)
      value_span = @session.span_for(value)
      span = source_span(target.span.start_byte, value_span.end_byte)
      @session.append(SyntaxNodeKind::Assign, span, children: [target_ref, value])
    end

    private def parse_expression(
      context : StatementContext,
      allow_specialized_assignments : Bool = true,
      allow_call_block : Bool = true,
      allow_instance_variable_assignments : Bool? = nil,
      allow_class_variable_op_assignments : Bool? = nil,
      allow_top_level_path_receiver_call : Bool = false,
      index_write_grant : IndexWriteStatementGrant? = nil,
      direct_method_body_call_block_grant : DirectMethodBodyCallBlockGrant? = nil,
    ) : NodeRef
      # Proc bodies share ExpressionParser's source-owned atom, suffix, and
      # arithmetic rules. The Proc-body owner validator narrows the resulting
      # tree before publication, while this keeps command calls and scoped
      # operators from acquiring a duplicate grammar here.
      return @expressions.parse(context) if context.proc_body?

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
            index_write_grant,
            direct_method_body_call_block_grant
          ),
          expression_continuation,
          method_call_block_condition_continuation(allow_call_block)
        )
      end
      expression = @ternary_parser.parse(
        -> { parse_relational(context, allow_top_level_path_receiver_call) },
        -> { parse_ternary_arm(context, allow_top_level_path_receiver_call) }
      )
      if operator = @op_assignments.operator_after_ignored
        expression = @op_assignments.parse(
          expression,
          operator,
          OpAssignmentTargetPolicy::LocalVariable,
          context,
          ->(rhs_context : StatementContext) do
            parse_expression(rhs_context, allow_top_level_path_receiver_call: allow_top_level_path_receiver_call)
          end
        )
      end
      expression
    end

    private def parse_ternary_arm(
      context : StatementContext,
      allow_top_level_path_receiver_call : Bool = false,
    ) : NodeRef
      @ternary_parser.parse(
        -> { parse_relational(context, allow_top_level_path_receiver_call) },
        -> { parse_ternary_arm(context, allow_top_level_path_receiver_call) }
      )
    end

    private def expression_continuation : ExpressionContinuation
      ->(context : StatementContext) { @expressions.parse(context) }
    end

    private def begin_rescue_protected_expression_continuation : ExpressionContinuation
      ->(context : StatementContext) do
        token = @session.expression_start_item(context).as?(ParseToken)
        if token && token.kind.keyword? && token.value == "return"
          @begin_rescue_body_parser.parse_protected_return(
            token,
            context,
            expression_continuation,
            control_body_statement_continuation,
            method_call_block_condition_continuation(false),
            method_if_condition_continuation
          )
        else
          @begin_rescue_body_parser.parse_protected_expression(
            context,
            ->(expression_context : StatementContext) { parse_expression(expression_context, false, false) }
          )
        end
      end
    end

    private def begin_rescue_return_continuation : Proc(ParseToken, NodeRef)
      ->(keyword : ParseToken) do
        @begin_rescue_body_parser.parse_rescue_return(
          keyword,
          expression_continuation,
          control_body_statement_continuation
        )
      end
    end

    private def case_subject_continuation : CaseSubjectContinuation
      ->(context : StatementContext) do
        token = @session.expression_start_item(context).as?(ParseToken)
        if token && assignment_ahead?(token)
          parse_assignment(token, context, false, false)
        else
          parse_expression(context, false, false)
        end
      end
    end

    private def case_condition_continuation : ExpressionContinuation
      ->(context : StatementContext) { @expressions.parse_when_condition(context) }
    end

    private def method_statement_expression_continuation(
      allow_specialized_assignments : Bool,
      allow_call_block : Bool,
      allow_instance_variable_assignments : Bool,
      allow_class_variable_op_assignments : Bool,
      index_write_grant : IndexWriteStatementGrant?,
      direct_method_body_call_block_grant : DirectMethodBodyCallBlockGrant?,
    ) : ExpressionContinuation
      # Nested callbacks inherit the old specialized/IVar policy separately
      # from the explicit visibility-self ClassVariable permission.
      statements = method_statement_continuation(
        allow_specialized_assignments,
        allow_class_variable_op_assignments,
        allow_index_write_statement: index_write_grant.try(&.allows_call_block_body) == true
      )
      ->(context : StatementContext) do
        @expressions.parse_statement(
          context,
          statements,
          allow_specialized_assignments,
          allow_call_block,
          allow_instance_variable_assignments,
          allow_class_variable_op_assignments,
          index_write_grant,
          direct_method_body_call_block_grant
        )
      end
    end

    private def method_call_block_condition_continuation(
      allow_call_block : Bool,
    ) : ExpressionContinuation
      # A newly admitted condition block is an expression-only slot. Do not
      # inherit method-level specialized or visibility assignment authority.
      statements = method_statement_continuation(false, false, false)
      ->(context : StatementContext) do
        @expressions.parse_condition_with_call_block(context, statements, allow_call_block)
      end
    end

    private def method_if_condition_continuation : ExpressionContinuation
      ->(context : StatementContext) do
        token = @session.current_token
        condition = if token && assignment_ahead?(token)
                      # A block-if assignment initializes an ordinary local binding. It
                      # does not inherit statement-slot permissions or call-block parsing.
                      parse_assignment(token, context, false, false)
                    else
                      @expressions.parse(context)
                    end
        reject_block_if_compound_assignment!(condition)
        condition
      end
    end

    private def method_while_condition_continuation : ExpressionContinuation
      ->(context : StatementContext) do
        token = @session.current_token
        if token && assignment_ahead?(token)
          # Preserve the While condition's expression-only RHS grammar. In
          # particular, do not route it through Parser#parse_expression,
          # which adds statement-level postfix-control handling.
          parse_assignment(
            token,
            context,
            false,
            false,
            rhs_expression: ->(rhs_context : StatementContext) { @expressions.parse(rhs_context) }
          )
        else
          @expressions.parse(context)
        end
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
                SyntaxNodeKind::Case,
                SyntaxNodeKind::WhenArm,
                SyntaxNodeKind::WhenBody,
                SyntaxNodeKind::ElseArm,
                SyntaxNodeKind::BeginRescue,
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
      allow_index_write_statement : Bool = false,
    ) : StatementContinuation
      ->(context : StatementContext, slot : StatementSlot) do
        parse_statement(
          context,
          slot,
          allow_specialized_assignments,
          allow_instance_variable_assignments,
          allow_class_variable_op_assignments: allow_class_variable_op_assignments,
          allow_index_write_statement: allow_index_write_statement
        )
      end
    end

    private def statement_continuation : StatementContinuation
      ->(context : StatementContext, slot : StatementSlot) { parse_statement(context, slot) }
    end

    private def control_body_statement_continuation : StatementContinuation
      ->(context : StatementContext, slot : StatementSlot) { parse_statement(context, slot, false) }
    end

    private def case_body_statement_continuation : StatementContinuation
      ->(context : StatementContext, slot : StatementSlot) { parse_statement(context, slot, false) }
    end

    private def parse_case_statement(
      token : ParseToken,
      context : StatementContext,
      slot : StatementSlot,
    ) : NodeRef
      @control_flow.note_case_statement!
      parse_case = -> {
        @case_parser.parse(
          token,
          context,
          case_body_statement_continuation,
          case_condition_continuation,
          case_subject_continuation,
          slot
        )
      }
      if @session.loop_transfer_case_authorized?
        @session.with_loop_transfer_body_scope { parse_case.call }
      else
        parse_case.call
      end
    end

    private def case_assignment_rhs_slot?(slot : StatementSlot) : Bool
      slot.in?(
        StatementSlot::DirectMethodBody,
        StatementSlot::DirectVisibilityMethodBody,
        StatementSlot::ControlBody,
        StatementSlot::CaseControlThenBody,
        StatementSlot::WhileBody,
        StatementSlot::CallBlockBody,
        StatementSlot::CaseArmBody,
        StatementSlot::DirectSelfCaseMethodBody,
        StatementSlot::DirectSelfCaseArmBody,
        StatementSlot::VisibilityCaseArmBody,
        StatementSlot::VisibilitySelfCaseMethodBody,
        StatementSlot::VisibilitySelfCaseArmBody
      )
    end

    private def parse_equality(context : StatementContext, allow_top_level_path_receiver_call : Bool = false) : NodeRef
      expression = parse_sum(context, allow_top_level_path_receiver_call)
      while token = current_token
        break unless token.kind.in?(LexTokenKind::EqualEqual, LexTokenKind::NotEqual)

        operator = token
        consume_item
        skip_horizontal_and_comments
        ensure_operand_after_operator(operator.value)
        right = parse_sum(context, allow_top_level_path_receiver_call)
        left_span = @session.span_for(expression)
        right_span = @session.span_for(right)
        expression = @session.append(
          SyntaxNodeKind::Call,
          source_span(left_span.start_byte, right_span.end_byte),
          name: operator.value,
          children: [expression, right],
          call_form: CallForm::Operator
        )
      end
      expression
    end

    private def parse_relational(context : StatementContext, allow_top_level_path_receiver_call : Bool = false) : NodeRef
      expression = parse_equality(context, allow_top_level_path_receiver_call)
      while token = current_token
        break unless token.kind.in?(LexTokenKind::Less, LexTokenKind::LessEqual, LexTokenKind::Greater, LexTokenKind::GreaterEqual)

        operator = token
        consume_item
        skip_horizontal_and_comments
        ensure_operand_after_operator(operator.value)
        right = parse_equality(context, allow_top_level_path_receiver_call)
        left_span = @session.span_for(expression)
        right_span = @session.span_for(right)
        expression = @session.append(
          SyntaxNodeKind::Call,
          source_span(left_span.start_byte, right_span.end_byte),
          name: operator.value,
          children: [expression, right],
          call_form: CallForm::Operator
        )
      end
      expression
    end

    private def parse_sum(context : StatementContext, allow_top_level_path_receiver_call : Bool = false) : NodeRef
      expression = parse_product(context, allow_top_level_path_receiver_call)
      loop do
        token = current_token
        break unless token

        if token.kind.in?(LexTokenKind::Plus, LexTokenKind::Minus)
          operator = token.value
          consume_item
          skip_horizontal_and_comments
          ensure_operand_after_operator(operator)
          right = parse_product(context, allow_top_level_path_receiver_call)
          left_span = @session.span_for(expression)
          right_span = @session.span_for(right)
          if @session.bare_call?(expression) && left_span.end_byte < token.span.start_byte && token.span.end_byte == right_span.start_byte
            unsupported(token.span, "signed argument call syntax is outside the parser slice")
          end
          expression = append_binary_call(operator, expression, right, left_span, right_span)
        elsif signed_integer_token?(token)
          sign = token.value.byte_slice(0, 1)
          sign_span = source_span(token.span.start_byte, token.span.start_byte + 1)
          left_span = @session.span_for(expression)
          if @session.bare_call?(expression) && left_span.end_byte < token.span.start_byte
            unsupported(sign_span, "signed argument call syntax is outside the parser slice")
          end
          consume_item
          right = parse_product_tail(unsigned_signed_integer(token), context, allow_top_level_path_receiver_call)
          right_span = @session.span_for(right)
          expression = append_binary_call(sign, expression, right, left_span, right_span)
        else
          break
        end
      end
      expression
    end

    private def parse_product(context : StatementContext, allow_top_level_path_receiver_call : Bool = false) : NodeRef
      parse_product_tail(parse_atom(context, allow_top_level_path_receiver_call), context, allow_top_level_path_receiver_call)
    end

    private def parse_product_tail(
      initial : NodeRef,
      context : StatementContext,
      allow_top_level_path_receiver_call : Bool = false,
    ) : NodeRef
      expression = initial
      while token = current_token
        break unless token.kind.star?

        operator = token

        consume_item
        skip_horizontal_and_comments
        ensure_operand_after_operator("*")
        right = parse_atom(context, allow_top_level_path_receiver_call)
        left_span = @session.span_for(expression)
        right_span = @session.span_for(right)
        splat_call_receiver = @session.bare_call?(expression) || @session.local_variable?(expression)
        if splat_call_receiver && !@session.parenthesized_expression?(expression) &&
           left_span.end_byte < operator.span.start_byte && operator.span.end_byte == right_span.start_byte
          unsupported(operator.span, "splat argument call syntax is outside the parser slice")
        end
        expression = @session.append(
          SyntaxNodeKind::Call,
          source_span(left_span.start_byte, right_span.end_byte),
          name: "*",
          children: [expression, right],
          call_form: CallForm::Operator
        )
      end
      expression
    end

    private def ensure_operand_after_operator(operator : String) : Nil
      if item = current_item
        if item.is_a?(ParseTrivia) && item.kind.newline?
          unsupported(item.span, "valid line continuation after #{operator} is outside the parser slice")
        end
        if token = item.as?(ParseToken)
          if token.kind.in?(LexTokenKind::Star,
               LexTokenKind::Less, LexTokenKind::LessEqual, LexTokenKind::Greater,
               LexTokenKind::GreaterEqual, LexTokenKind::EqualEqual, LexTokenKind::NotEqual)
            unsupported(token.span, "unary or repeated operator syntax is outside the parser slice")
          end
        end
      else
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator}")
      end
    end

    private def parse_atom(context : StatementContext, allow_top_level_path_receiver_call : Bool = false) : NodeRef
      skip_horizontal_and_comments
      item = current_item
      unless token = item.as?(ParseToken)
        if item
          if item.is_a?(ParseTrivia) && item.kind.newline?
            reject(item.span, ParseIssueCode::ExpectedExpression, "expected an expression before newline")
          end
          unsupported(item.span, "expression form is outside the parser slice")
        end
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected an expression")
      end

      case token.kind
      when .proc_arrow?
        @expressions.parse_proc_literal_atom(token, context)
      when .char_literal?
        consume_item
        @session.append(SyntaxNodeKind::CharLiteral, token.span, value: token.value)
      when .integer_literal?
        consume_item
        parse_integer(token)
      when .string_literal?
        consume_item
        @session.append(SyntaxNodeKind::StringLiteral, token.span, value: token.value)
      when .class_variable?
        name = @expressions.validated_class_variable_name(token)
        if operator = @session.peek_after_ignored(1).as?(ParseToken)
          if operator.kind.in?(LexTokenKind::PlusAssign, LexTokenKind::MinusAssign, LexTokenKind::StarAssign)
            unsupported(operator.span, "ClassVariable OpAssign is outside an admitted nominal or method statement")
          end
        end
        consume_item
        @session.append(SyntaxNodeKind::ClassVariable, token.span, name: name)
      when .identifier?
        if parenthesized_call_ahead?
          parse_direct_call(token, context)
        else
          consume_item
          parse_name(token)
        end
      when .constant?
        if allow_top_level_path_receiver_call && top_level_path_receiver_call_ahead?(token)
          @top_level_path_receiver_call_parser.parse(token) { parse_expression(context) }
        else
          unsupported(token.span, "expression token is outside the parser slice")
        end
      when .left_paren?
        parse_parenthesized(token, context)
      when .bang?
        parse_not(token, context, allow_top_level_path_receiver_call)
      when .keyword?
        case token.value
        when "true", "false"
          consume_item
          @session.append(SyntaxNodeKind::BoolLiteral, token.span, value: token.value)
        when "if"
          parse_if(token, context)
        when "while"
          parse_while(token, context)
        when "end", "then", "else", "elsif"
          reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{token.value}")
        else
          unsupported(token.span, "keyword expression is outside the parser slice")
        end
      when .plus?
        parse_unary(token, context)
      when .minus?
        parse_unary(token, context)
      when .right_paren?
        reject(token.span, ParseIssueCode::ExpectedExpression, "expected an expression before ')'")
      else
        unsupported(token.span, "expression token is outside the parser slice")
      end
    end

    private def parse_integer(token : ParseToken) : NodeRef
      spelling = token.value
      int64_result = DecimalInt64Literal.inspect(spelling)
      if int64_result.status.valid?
        append_decimal_int64(spelling, token.span, int64_result)
      elsif int64_result.status.out_of_range?
        unsupported(token.span, "integer is outside the admitted Int64 range")
      elsif uint64 = DecimalUInt64Literal.decode(spelling)
        payload = IntegerLiteralPayload.new(spelling, uint64, IntegerLiteralKind::DecimalUInt64)
        @session.append(SyntaxNodeKind::NumberLiteral, token.span, value: uint64.to_s, integer_literal: payload)
      elsif spelling.ends_with?(DecimalUInt64Literal::SUFFIX)
        unsupported(token.span, "malformed decimal UInt64 literal")
      elsif spelling.starts_with?("0x") || spelling.starts_with?("0X")
        digits = spelling.byte_slice(2, spelling.bytesize - 5)
        value = digits.to_i64?(16)
        unsupported(token.span, "hexadecimal integer is outside the admitted UInt8 range") unless value && value <= 255
        payload = IntegerLiteralPayload.new(spelling, value.not_nil!, IntegerLiteralKind::HexUInt8)
        @session.append(SyntaxNodeKind::NumberLiteral, token.span, value: value.not_nil!.to_s, integer_literal: payload)
      elsif uint8 = DecimalUInt8Literal.decode(spelling)
        payload = IntegerLiteralPayload.new(spelling, uint8, IntegerLiteralKind::DecimalUInt8)
        @session.append(SyntaxNodeKind::NumberLiteral, token.span, value: uint8.to_s, integer_literal: payload)
      else
        bare_result = DecimalBareInt64Literal.inspect(spelling)
        if bare_result.status.valid?
          append_decimal_int64(spelling, token.span, bare_result)
        elsif bare_result.status.out_of_range?
          raise ParserAbort.new(
            ParseStatus::Unsupported,
            ParseIssue.new(ParseIssueCode::IntegerOutOfRange, "integer is outside the admitted Int64 range", token.span)
          )
        else
          parsed_value = spelling.to_i64?
          unsupported(token.span, "integer is outside the admitted Int64 range") unless parsed_value
          payload = IntegerLiteralPayload.new(spelling, parsed_value.not_nil!, IntegerLiteralKind::Decimal)
          @session.append(SyntaxNodeKind::NumberLiteral, token.span, value: spelling, integer_literal: payload)
        end
      end
    end

    private def parse_unary(operator : ParseToken, context : StatementContext) : NodeRef
      @session.with_nesting(operator.span, "unary") do
        consume_item
        skip_horizontal_and_comments
        ensure_operand_after_operator(operator.value)
        operand = parse_atom(context)
        operand_span = @session.span_for(operand)
        @session.append(
          SyntaxNodeKind::Call,
          source_span(operator.span.start_byte, operand_span.end_byte),
          name: operator.value,
          children: [operand],
          call_form: CallForm::Operator
        )
      end
    end

    private def parse_not(operator : ParseToken, context : StatementContext, allow_top_level_path_receiver_call : Bool) : NodeRef
      @session.with_nesting(operator.span, "unary not") do
        consume_item
        skip_not_operand_gap
        ensure_not_operand_after!(operator)
        operand = parse_atom(context, allow_top_level_path_receiver_call)
        operand_span = @session.span_for(operand)
        @session.append(
          SyntaxNodeKind::Not,
          source_span(operator.span.start_byte, operand_span.end_byte),
          children: [operand]
        )
      end
    end

    private def skip_not_operand_gap : Nil
      loop do
        item = current_item
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        consume_item
      end
    end

    private def ensure_not_operand_after!(operator : ParseToken) : Nil
      if item = current_item
        if token = item.as?(ParseToken)
          if token.kind.in?(LexTokenKind::Comma, LexTokenKind::RightParen, LexTokenKind::Semicolon,
               LexTokenKind::Or, LexTokenKind::And, LexTokenKind::BitwiseAnd,
               LexTokenKind::EqualEqual, LexTokenKind::NotEqual, LexTokenKind::Less,
               LexTokenKind::LessEqual, LexTokenKind::Greater, LexTokenKind::GreaterEqual)
            reject(token.span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
          end
        end
      else
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
      end
    end

    private def signed_integer_token?(token : ParseToken) : Bool
      token.kind.integer_literal? && token.value.bytesize > 1 &&
        token.value.byte_at(0).in?(0x2b_u8, 0x2d_u8)
    end

    private def unsigned_signed_integer(token : ParseToken) : NodeRef
      digits = token.value.byte_slice(1, token.value.bytesize - 1)
      span = source_span(token.span.start_byte + 1, token.span.end_byte)
      int64_result = DecimalInt64Literal.inspect(digits)
      if int64_result.status.valid?
        return append_decimal_int64(digits, span, int64_result)
      elsif int64_result.status.out_of_range?
        reject(span, ParseIssueCode::IntegerOutOfRange, "integer is outside the admitted Int64 range")
      end

      bare_result = DecimalBareInt64Literal.inspect(digits)
      if bare_result.status.valid?
        return append_decimal_int64(digits, span, bare_result)
      elsif bare_result.status.out_of_range?
        reject(span, ParseIssueCode::IntegerOutOfRange, "integer is outside the admitted Int64 range")
      end

      parsed_value = digits.to_i64?
      unsupported(span, "integer is outside the admitted Int64 range") unless parsed_value
      payload = IntegerLiteralPayload.new(digits, parsed_value.not_nil!, IntegerLiteralKind::Decimal)
      @session.append(SyntaxNodeKind::NumberLiteral, span, value: digits, integer_literal: payload)
    end

    private def append_decimal_int64(spelling : String, span : SourceSpan, result : DecimalInt64LiteralResult) : NodeRef
      value = result.value || raise ArgumentError.new("valid decimal Int64 result requires a value")
      normalized = result.normalized_value || raise ArgumentError.new("valid decimal Int64 result requires normalized text")
      payload = IntegerLiteralPayload.new(spelling, value, IntegerLiteralKind::Decimal)
      @session.append(SyntaxNodeKind::NumberLiteral, span, value: normalized, integer_literal: payload)
    end

    private def append_binary_call(operator : String, left : NodeRef, right : NodeRef, left_span : SourceSpan, right_span : SourceSpan) : NodeRef
      @session.append(
        SyntaxNodeKind::Call,
        source_span(left_span.start_byte, right_span.end_byte),
        name: operator,
        children: [left, right],
        call_form: CallForm::Operator
      )
    end

    private def parse_name(token : ParseToken) : NodeRef
      state = @session.binding_state(token.value)
      if state.try(&.initializing?)
        reject(token.span, ParseIssueCode::SelfInitialization, "#{token.value} is read before initialization")
      elsif state.try(&.bound?)
        @session.append(SyntaxNodeKind::Var, token.span, name: token.value)
      else
        @session.append(SyntaxNodeKind::Call, token.span, name: token.value, call_form: CallForm::Implicit, name_span: token.span)
      end
    end

    private def parenthesized_call_ahead? : Bool
      item = @session.peek_after_ignored(1)
      item.is_a?(ParseToken) && item.kind.left_paren?
    end

    private def top_level_path_receiver_call_ahead?(owner : ParseToken) : Bool
      dot = @session.raw_item_at(1).as?(ParseToken)
      dot ? dot.kind.dot? && dot.span.start_byte == owner.span.end_byte : false
    end

    private def parse_direct_call(name : ParseToken, context : StatementContext) : NodeRef
      consume_item
      skip_horizontal_and_comments
      opening = current_item.as?(ParseToken) || reject(name.span, ParseIssueCode::UnexpectedToken, "expected '(' after method name")
      reject(opening.span, ParseIssueCode::UnexpectedToken, "expected '(' after method name") unless opening.kind.left_paren?
      consume_item
      @session.with_nesting(name.span, "call") do
        arguments = [] of NodeRef
        skip_horizontal_and_comments
        if item = current_item
          unsupported(item.span, "multiline parenthesized calls are outside the parser slice") if item.is_a?(ParseTrivia) && item.kind.newline?
        end

        unless current_item.as?(ParseToken).try(&.kind.right_paren?)
          if current_item.nil?
            reject(eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call")
          end
          loop do
            argument = parse_expression(context)
            arguments << argument
            skip_horizontal_and_comments
            item = current_item
            case item
            when ParseToken
              if item.kind.comma?
                consume_item
                skip_horizontal_and_comments
                if newline = current_item.as?(ParseTrivia)
                  unsupported(newline.span, "multiline parenthesized calls are outside the parser slice") if newline.kind.newline?
                end
                break if current_item.as?(ParseToken).try(&.kind.right_paren?)
              elsif item.kind.right_paren?
                break
              else
                unsupported(item.span, "direct-call argument syntax is outside the parser slice")
              end
            when ParseTrivia
              unsupported(item.span, "multiline parenthesized calls are outside the parser slice") if item.kind.newline?
              unsupported(item.span, "direct-call argument syntax is outside the parser slice")
            when nil
              reject(eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call")
            else
              unsupported(item.span, "direct-call argument syntax is outside the parser slice")
            end

            break if current_item.as?(ParseToken).try(&.kind.right_paren?)
          end
        end

        closing = current_item.as?(ParseToken)
        reject(eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call") unless closing
        reject(closing.span, ParseIssueCode::UnexpectedToken, "expected ')' to close call") unless closing.kind.right_paren?
        consume_item
        @session.append(
          SyntaxNodeKind::Call,
          source_span(name.span.start_byte, closing.span.end_byte),
          name: name.value,
          children: arguments,
          call_form: CallForm::ParenthesizedDirect,
          name_span: name.span
        )
      end
    end

    private def parse_function_body : Tuple(NodeRef?, ParseToken)
      body_statements = parse_control_body(["end"], StatementContext::FunctionBody)
      terminator = consume_control_end!("def")
      {body_node(body_statements), terminator}
    end

    private def parse_parenthesized(open : ParseToken, context : StatementContext) : NodeRef
      consume_item
      @session.with_nesting(open.span, "parenthesis") do
        skip_horizontal_and_comments
        if item = current_item
          if item.is_a?(ParseTrivia) && item.kind.newline?
            unsupported(item.span, "multiline parentheses are outside the parser slice")
          end
        end
        inner = parse_expression(context)
        skip_horizontal_and_comments
        case item = current_item
        when ParseToken
          if item.kind.right_paren?
            consume_item
            inner_span = @session.span_for(inner)
            @session.append(
              SyntaxNodeKind::ExpressionsParen,
              source_span(open.span.start_byte, item.span.end_byte),
              children: [inner]
            )
          elsif item.kind.semicolon?
            unsupported(item.span, "grouped statement sequences are outside the parser slice")
          else
            unsupported(item.span, "parenthesized expression form is outside the parser slice")
          end
        when ParseTrivia
          if item.kind.newline?
            unsupported(item.span, "multiline parentheses are outside the parser slice")
          else
            unsupported(item.span, "parenthesized expression form is outside the parser slice")
          end
        when nil
          reject(eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close group")
        else
          unsupported(item.span, "parenthesized expression form is outside the parser slice")
        end
      end
    end

    private def parse_if(open : ParseToken, context : StatementContext) : NodeRef
      consume_item
      @session.with_nesting(open.span, "if") do
        condition = parse_expression(context)
        unsupported_separator = !consume_control_separators
        body_context = context.function_body? ? StatementContext::FunctionBody : StatementContext::ControlBody
        then_statements = parse_control_body(["elsif", "else", "end"], body_context)
        unsupported_body = then_statements.empty?
        saw_elsif = false

        while control_keyword?("elsif")
          saw_elsif = true
          consume_item
          elsif_condition = parse_expression(context)
          unsupported_separator ||= !consume_control_separators
          elsif_body = parse_control_body(["elsif", "else", "end"], body_context)
          unsupported_body ||= elsif_body.empty?
          # Keep parsing every arm so a missing matching `end` is still a syntax
          # error instead of being hidden by this increment's Unsupported edge.
          elsif_condition
        end

        else_statements = [] of NodeRef
        saw_else = false
        if control_keyword?("else")
          saw_else = true
          consume_item
          unsupported_separator ||= !consume_control_separators
          else_statements = parse_control_body(["end"], body_context)
          unsupported_body ||= else_statements.empty?
        end

        terminator = consume_control_end!("if")
        complete_span = source_span(open.span.start_byte, terminator.span.end_byte)
        if !saw_else || saw_elsif || unsupported_body || unsupported_separator
          unsupported(complete_span, "this valid if form is outside the bounded control slice")
        end

        then_body = body_node(then_statements)
        else_body = body_node(else_statements)
        @session.append(
          SyntaxNodeKind::If,
          complete_span,
          children: [condition, then_body.not_nil!, else_body.not_nil!]
        )
      end
    end

    private def parse_while(open : ParseToken, context : StatementContext) : NodeRef
      consume_item
      @session.with_nesting(open.span, "while") do
        condition = parse_expression(context)
        unsupported_separator = !consume_control_separators
        body_context = context.function_body? ? StatementContext::FunctionBody : StatementContext::ControlBody
        statements = parse_control_body(["end"], body_context)
        terminator = consume_control_end!("while")
        complete_span = source_span(open.span.start_byte, terminator.span.end_byte)
        if statements.empty? || unsupported_separator
          unsupported(complete_span, "this valid while form is outside the bounded control slice")
        end

        body = body_node(statements)
        @session.append(SyntaxNodeKind::While, complete_span, children: [condition, body.not_nil!])
      end
    end

    private def consume_control_separators : Bool
      separated = false
      loop do
        skip_horizontal_and_comments
        item = current_item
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

      if token = current_token
        if token.kind.keyword? && token.value == "then"
          reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected keyword then")
        end
      end
      separated
    end

    private def parse_control_body(stop_words : Array(String), context : StatementContext) : Array(NodeRef)
      statements = [] of NodeRef
      skip_separators
      loop do
        item = current_item
        break unless item

        if token = item.as?(ParseToken)
          break if token.kind.keyword? && stop_words.includes?(token.value)
          if token.kind.keyword? && token.value.in?("else", "elsif", "end", "then")
            reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{token.value}")
          end
        end

        statements << parse_statement(context, StatementSlot::ControlBody)
        skip_horizontal_and_comments
        case item = current_item
        when nil
          break
        when ParseTrivia
          if item.kind.newline?
            skip_separators
          else
            unsupported(item.span, "unexpected trivia after control expression")
          end
        when ParseToken
          if item.kind.semicolon?
            consume_item
            skip_separators
          elsif item.kind.keyword? && stop_words.includes?(item.value)
            break
          elsif item.kind.keyword? && item.value.in?("else", "elsif", "end", "then")
            reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{item.value}")
          else
            unsupported(item.span, "valid same-line control-body syntax is outside the parser slice")
          end
        else
          unsupported(item.span, "control-body syntax is outside the parser slice")
        end
      end
      statements
    end

    private def control_keyword?(word : String) : Bool
      if token = current_token
        token.kind.keyword? && token.value == word
      else
        false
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

    private def skip_separators : Nil
      loop do
        skip_horizontal_and_comments
        item = current_item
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
