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
    @statement_body_parser : StatementBodyParser
    @nominal_parser : NominalDeclarationParser
    @expressions : ExpressionParser
    @function_definition_parser : FunctionDefinitionParser
    @assignment_rhs_if_expressions : AssignmentRhsIfExpressionParser
    @typed_local_declaration_parser : TypedLocalDeclarationParser
    @control_flow : ControlFlowParser
    @begin_rescue_body_parser : BeginRescueBodyParser
    @case_parser : CaseParser
    @begin_rescue_parser : BeginRescueParser
    @begin_body_family_parser : BeginBodyFamilyParser
    @yield_statement_parser : YieldStatementParser

    def initialize(@session : ParseSession)
      @statement_body_parser = StatementBodyParser.new(@session)
      proc_body_statements = ->(context : StatementContext, slot : StatementSlot) { parse_statement(context, slot) }
      scalar_control_expression = ->(token : ParseToken, context : StatementContext) do
        if context.top_level? || context.function_body? || context.control_body?
          case token.value
          when "if"
            parse_if(token, context)
          when "while"
            parse_while(token, context)
          else
            nil
          end
        else
          nil
        end
      end
      @expressions = ExpressionParser.new(@session, proc_body_statements, scalar_control_expression)
      @function_definition_parser = FunctionDefinitionParser.new(@session, @expressions, -> { parse_function_body })
      @assignment_rhs_if_expressions = AssignmentRhsIfExpressionParser.new(@session, @expressions)
      @typed_local_declaration_parser = TypedLocalDeclarationParser.new(@session, @expressions)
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

      loop do
        statement = @session.with_empty_typed_hash_preflight do
          skip_separators
          if current_item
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
        return @expressions.parse_admitted_super_call(token, context)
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

      instance_variable_assignments = if allow_instance_variable_assignments.nil?
                                        allow_specialized_assignments
                                      else
                                        allow_instance_variable_assignments.not_nil!
                                      end
      assignment_target_ahead = assignment_ahead?(token) ||
                                (context.method_body? && instance_variable_assignments && instance_variable_assignment_ahead?(token))

      if assignment_target_ahead
        call_block_body_brace_grant = if token.kind.identifier? && context.method_body? && slot.call_block_body?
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
          assignment_rhs_expression = if context.method_body?
                                        method_statement_expression_continuation(
                                          allow_specialized_assignments,
                                          true,
                                          instance_variable_assignments,
                                          class_variable_op_assignments,
                                          nil
                                        )
                                      end
          assignment = ->(assignment_context : StatementContext) do
            parse_assignment(
              token,
              assignment_context,
              allow_specialized_assignments,
              allow_class_variable_op_assignments: class_variable_op_assignments,
              call_block_body_brace_grant: call_block_body_brace_grant,
              assignment_rhs_if_grant: assignment_rhs_if_grant,
              statement_slot: slot,
              rhs_expression: assignment_rhs_expression
            )
          end
          if context.method_body?
            @control_flow.parse_expression(
              context,
              assignment,
              expression_continuation,
              method_call_block_condition_continuation(true)
            )
          else
            assignment.call(context)
          end
        end
      else
        index_write_grant = if context.method_body? &&
                               (slot.direct_method_body? || (slot.call_block_body? && allow_index_write_statement))
                              IndexWriteStatementGrant.new(token.span.start_byte, slot.direct_method_body?)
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
                             index_write_grant: index_write_grant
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
                             index_write_grant: index_write_grant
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
                           index_write_grant: index_write_grant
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

    private def instance_variable_assignment_ahead?(target : ParseToken) : Bool
      return false unless target.kind.instance_variable?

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

      if target.kind.identifier?
        previous = @session.binding_state(target.value)
        if previous.nil?
          @session.begin_binding(target.value)
        elsif previous.initializing?
          reject(target.span, ParseIssueCode::SelfInitialization, "#{target.value} is still initializing")
        end
      end

      skip_horizontal_and_comments
      if current_item.as?(ParseTrivia).try(&.kind.newline?)
        item = current_item.as(ParseTrivia)
        unsupported(item.span, "line continuation after '=' is outside the parser slice")
      end
      if current_item.nil?
        reject(eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
      end
      proc_body_brace_call_block_grant = if target.kind.identifier? && context.proc_body? && statement_slot == StatementSlot::ProcLiteralBody
                                           rhs = current_token || reject(eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
                                           ProcBodyBraceCallBlockGrant.new(rhs.span.start_byte)
                                         end

      if begin_token = current_token
        if target.kind.identifier? && begin_token.kind.keyword? && begin_token.value == "begin"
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
                  expression = if continuation = rhs_expression
                                 continuation.call(context)
                               else
                                 parse_expression(
                                   context,
                                   allow_specialized_assignments,
                                   allow_call_block,
                                   allow_class_variable_op_assignments: allow_class_variable_op_assignments
                                 )
                               end
                  @expressions.attach_assignment_brace_call_block(expression, context, grant)
                end
              elsif grant = proc_body_brace_call_block_grant
                @session.with_brace_call_block_tokens do
                  expression = if continuation = rhs_expression
                                 continuation.call(context)
                               else
                                 parse_expression(
                                   context,
                                   allow_specialized_assignments,
                                   allow_call_block,
                                   allow_class_variable_op_assignments: allow_class_variable_op_assignments
                                 )
                               end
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
      @session.bind(target.value) if target.kind.identifier?
      target_kind = target.kind.instance_variable? ? SyntaxNodeKind::InstanceVariable : SyntaxNodeKind::Var
      target_ref = @session.append(target_kind, target.span, name: target.value)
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
      index_write_grant : IndexWriteStatementGrant? = nil,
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
            index_write_grant
          ),
          expression_continuation,
          method_call_block_condition_continuation(allow_call_block)
        )
      end
      @expressions.parse(context, index_write_grant)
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
    ) : ExpressionContinuation
      # Nested callbacks inherit the old specialized/IVar policy separately
      # from the explicit visibility-self ClassVariable permission.
      statements = method_statement_continuation(
        allow_specialized_assignments,
        allow_class_variable_op_assignments,
        allow_index_write_statement: index_write_grant.try(&.allows_call_block_body) == true
      )
      ->(context : StatementContext) do
        assignment_rhs_expression = ->(rhs_context : StatementContext) do
          method_statement_expression_continuation(
            allow_specialized_assignments,
            allow_call_block,
            allow_instance_variable_assignments,
            allow_class_variable_op_assignments,
            index_write_grant
          ).call(rhs_context)
        end
        instance_variable_assignment = ->(target : ParseToken, assignment_context : StatementContext) do
          parse_assignment(
            target,
            assignment_context,
            allow_specialized_assignments,
            allow_call_block,
            allow_class_variable_op_assignments: allow_class_variable_op_assignments,
            rhs_expression: assignment_rhs_expression
          )
        end
        @expressions.parse_statement(
          context,
          statements,
          allow_specialized_assignments,
          allow_call_block,
          allow_instance_variable_assignments,
          allow_class_variable_op_assignments,
          index_write_grant,
          instance_variable_assignment: instance_variable_assignment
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

    private def parse_function_body : Tuple(NodeRef?, ParseToken)
      body_statements = parse_control_body(["end"], StatementContext::FunctionBody)
      terminator = consume_control_end!("def")
      {body_node(body_statements), terminator}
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
      skip_separators
      @statement_body_parser.parse_control_sequence(
        stop_words,
        statement_continuation,
        context,
        StatementSlot::ControlBody,
        "unexpected trivia after control expression",
        "valid same-line control-body syntax is outside the parser slice",
        "control-body syntax is outside the parser slice"
      ) do
        skip_separators
        true
      end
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
