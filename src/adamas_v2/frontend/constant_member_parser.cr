module AdamasV2
  # Parses direct Path constant assignments while keeping nominal layout and
  # visibility rules separate from the measured Lib RHS layout.
  private class ConstantMemberParser
    @session : ParseSession
    @expressions : ExpressionParser
    @layout : SyntaxSourceLayout
    @transfer_entry_guard : CommonTransferEntryGuard
    @proc_body_statements : StatementContinuation

    def initialize(@session : ParseSession, proc_body_statements : StatementContinuation)
      @proc_body_statements = proc_body_statements
      @expressions = ExpressionParser.new(@session, proc_body_statements)
      @layout = SyntaxSourceLayout.new(@session.revision)
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def handles?(token : ParseToken) : Bool
      token.kind.constant? || token.kind.double_colon?
    end

    def parse(token : ParseToken) : NodeRef
      parse_assignment(token, allow_rhs_newlines: false, member_name: "nominal constant")
    end

    def parse_lib_constant(token : ParseToken) : NodeRef
      parse_assignment(token, allow_rhs_newlines: true, member_name: "lib constant")
    end

    private def parse_assignment(token : ParseToken, allow_rhs_newlines : Bool, member_name : String) : NodeRef
      target, operator = parse_target_and_operator(token, member_name)
      target_span = @session.span_for(target)

      # The RHS lookahead must see the same parser-directed brace token as the
      # expression parser. Nominal members are not method-body statements, so
      # they do not already sit under the statement-level empty-hash preflight.
      skip_rhs_newlines if allow_rhs_newlines
      rhs_token = @session.with_empty_typed_hash_preflight { @session.current_token }
      unless rhs_token
        item = @session.current_item
        if item.nil? || missing_value_after_line_break?(item)
          @session.reject(operator.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
        end
        @session.unsupported(item.not_nil!.span, "nominal constant assignment value must follow '=' on the same line")
      end
      if allow_rhs_newlines && (rhs_token.kind.semicolon? || (rhs_token.kind.keyword? && rhs_token.value == "end"))
        @session.reject(operator.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
      end
      unless allow_rhs_newlines || @layout.skip_horizontal_only(operator.span.end_byte, rhs_token.span.start_byte) == rhs_token.span.start_byte
        @session.unsupported(rhs_token.span, "nominal constant assignment value must follow '=' with horizontal spacing")
      end

      value = @session.with_constant_assignment_rhs_scope do
        @session.with_bindings(Set(String).new) do
          if rhs_token.kind.double_colon?
            @expressions.parse_path("#{member_name} value")
          else
            @transfer_entry_guard.reject_leading_transfer!(StatementContext::NominalBody, "#{member_name} initializer")
            @expressions.parse_statement(
              StatementContext::NominalBody,
              @proc_body_statements,
              allow_specialized_assignments: false,
              allow_call_block: true,
              call_block_body_context: StatementContext::ControlBody
            )
          end
        end
      end
      value_span = @session.span_for(value)
      if @session.path_node?(value) && !@session.valid_constant_path?(value)
        @session.unsupported(value_span, "#{member_name} Path trivia is outside the SourceSpan slice")
      end

      @session.append(
        SyntaxNodeKind::Assign,
        @session.source_span(target_span.start_byte, value_span.end_byte),
        children: [target, value]
      )
    end

    def parse_visibility_modifier(keyword : ParseToken) : NodeRef
      @session.consume_item
      target_token = @session.current_token
      unless target_token && handles?(target_token)
        item = @session.current_item
        @session.unsupported(item ? item.span : keyword.span, "nominal member form is outside the SourceSpan slice")
      end
      unless @layout.skip_horizontal_only(keyword.span.end_byte, target_token.span.start_byte) == target_token.span.start_byte
        @session.unsupported(keyword.span, "nominal member form is outside the SourceSpan slice")
      end

      visibility = keyword.value == "private" ? DeclarationVisibility::Private : DeclarationVisibility::Protected
      assignment = parse(target_token)
      @session.append(
        SyntaxNodeKind::VisibilityModifier,
        @session.source_span(keyword.span.start_byte, @session.span_for(assignment).end_byte),
        children: [assignment],
        visibility: visibility
      )
    end

    private def parse_target_and_operator(token : ParseToken, member_name : String = "nominal constant") : Tuple(NodeRef, ParseToken)
      @session.with_scan_decision(LexScanDecision::TypeColon) do
        target = @expressions.parse_path(
          "#{member_name} target",
          stop_at_nominal_compound_assignment: true
        )
        target_span = @session.span_for(target)
        unless @session.valid_constant_path?(target)
          @session.unsupported(target_span, "#{member_name} Path trivia is outside the SourceSpan slice")
        end

        if compound_assignment = @session.nominal_constant_compound_assignment_ahead?(target_span.end_byte)
          @session.reject(
            compound_assignment.span,
            ParseIssueCode::InvalidAssignmentTarget,
            "#{member_name} assignment requires '='"
          )
        end

        operator = @session.current_token
        if operator && operator.kind.colon?
          @session.reject(operator.span, ParseIssueCode::UnexpectedToken, "typed #{member_name}s are outside the parser slice")
        end
        unless operator
          item = @session.current_item
          message = member_name == "nominal constant" ? "nominal member form is outside the SourceSpan slice" : "#{member_name} member form is outside the SourceSpan slice"
          @session.unsupported(item ? item.span : target_span, message)
        end
        unless operator.kind.assign?
          if operator.kind.dot? && member_name == "nominal constant"
            @session.unsupported(operator.span, "calls on a constant are outside the nominal member slice")
          end
          @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "#{member_name} assignment requires '='")
        end
        unless @layout.skip_horizontal_only(target_span.end_byte, operator.span.start_byte) == operator.span.start_byte
          @session.unsupported(operator.span, "#{member_name} target and '=' require horizontal-only spacing")
        end

        @session.consume_item
        {target, operator}
      end
    end

    private def missing_value_after_line_break?(item : ParseEvent) : Bool
      trivia = item.as?(ParseTrivia)
      return false unless trivia && trivia.kind.newline?

      following = @session.peek_after_ignored(1)
      return true unless following

      token = following.as?(ParseToken)
      token.try { |item| item.kind.keyword? && item.value == "end" } == true
    end

    private def skip_rhs_newlines : Nil
      loop do
        trivia = @session.current_item.as?(ParseTrivia)
        break unless trivia && trivia.kind.newline?
        @session.consume_item
      end
    end
  end
end
