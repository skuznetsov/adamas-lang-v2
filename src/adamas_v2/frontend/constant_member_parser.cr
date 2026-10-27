module AdamasV2
  # Parses a direct nominal Path assignment while preserving nominal target,
  # layout, and visibility boundaries around the shared expression grammar.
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
      target, operator = parse_target_and_operator(token)
      target_span = @session.span_for(target)

      # The RHS lookahead must see the same parser-directed brace token as the
      # expression parser. Nominal members are not method-body statements, so
      # they do not already sit under the statement-level empty-hash preflight.
      rhs_token = @session.with_empty_typed_hash_preflight { @session.current_token }
      unless rhs_token
        item = @session.current_item
        if item.nil? || missing_value_after_line_break?(item)
          @session.reject(operator.span, ParseIssueCode::ExpectedExpression, "expected an expression after '='")
        end
        @session.unsupported(item.not_nil!.span, "nominal constant assignment value must follow '=' on the same line")
      end
      unless @layout.skip_horizontal_only(operator.span.end_byte, rhs_token.span.start_byte) == rhs_token.span.start_byte
        @session.unsupported(rhs_token.span, "nominal constant assignment value must follow '=' with horizontal spacing")
      end

      value = @session.with_constant_assignment_rhs_scope do
        @session.with_bindings(Set(String).new) do
          if rhs_token.kind.double_colon?
            @expressions.parse_path("nominal constant value")
          else
            @transfer_entry_guard.reject_leading_transfer!(StatementContext::NominalBody, "nominal constant initializer")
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
      if @session.path_node?(value) && !@session.valid_nominal_constant_path?(value)
        @session.unsupported(value_span, "nominal constant Path trivia is outside the SourceSpan slice")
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

    private def parse_target_and_operator(token : ParseToken) : Tuple(NodeRef, ParseToken)
      @session.with_scan_decision(LexScanDecision::TypeColon) do
        target = @expressions.parse_path(
          "nominal constant target",
          stop_at_nominal_compound_assignment: true
        )
        target_span = @session.span_for(target)
        unless @session.valid_nominal_constant_path?(target)
          @session.unsupported(target_span, "nominal constant Path trivia is outside the SourceSpan slice")
        end

        if compound_assignment = @session.nominal_constant_compound_assignment_ahead?(target_span.end_byte)
          @session.reject(
            compound_assignment.span,
            ParseIssueCode::InvalidAssignmentTarget,
            "nominal constant assignment requires '='"
          )
        end

        operator = @session.current_token
        if operator && operator.kind.colon?
          @session.reject(operator.span, ParseIssueCode::UnexpectedToken, "typed nominal constants are outside the parser slice")
        end
        unless operator
          item = @session.current_item
          @session.unsupported(item ? item.span : target_span, "nominal member form is outside the SourceSpan slice")
        end
        unless operator.kind.assign?
          @session.reject(operator.span, ParseIssueCode::InvalidAssignmentTarget, "nominal constant assignment requires '='")
        end
        unless @layout.skip_horizontal_only(target_span.end_byte, operator.span.start_byte) == operator.span.start_byte
          @session.unsupported(operator.span, "nominal constant target and '=' require horizontal-only spacing")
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
  end
end
