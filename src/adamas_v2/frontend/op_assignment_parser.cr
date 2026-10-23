module AdamasV2
  # Owns the shared source production for the measured compound operators.
  # Target eligibility and publication stay with PlainAssignmentParser so
  # callers cannot create a second lvalue policy beside ordinary assignment.
  private class OpAssignmentParser
    @session : ParseSession
    @plain_assignments : PlainAssignmentParser
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(@session : ParseSession, @plain_assignments : PlainAssignmentParser)
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def operator_after_ignored(offset : Int32 = 0) : ParseToken?
      token = @session.peek_after_ignored(offset).as?(ParseToken)
      return nil unless token
      return nil unless operator_name(token)

      token
    end

    def operator_after_target(target : ParseToken) : ParseToken?
      operator = operator_after_ignored(1)
      return nil unless operator
      layout = SyntaxSourceLayout.new(@session.revision)
      return nil unless layout.skip_horizontal_only(target.span.end_byte, operator.span.start_byte) == operator.span.start_byte

      operator
    end

    def operator_after_expression_span(span : SourceSpan) : ParseToken?
      operator = operator_after_ignored
      return nil unless operator
      layout = SyntaxSourceLayout.new(@session.revision)
      return nil unless layout.skip_horizontal_only(span.end_byte, operator.span.start_byte) == operator.span.start_byte

      operator
    end

    def operator_name(token : ParseToken) : String?
      case token.kind
      when .plus_assign?  then "+"
      when .minus_assign? then "-"
      when .star_assign?  then "*"
      else                     nil
      end
    end

    def parse(
      target : PlainAssignmentTarget,
      operator : ParseToken,
      context : StatementContext,
      rhs_parser : ExpressionContinuation,
    ) : NodeRef
      stem = operator_name(operator)
      unless stem
        @session.reject(operator.span, ParseIssueCode::UnexpectedToken, "expected a compound assignment operator")
      end

      unless target.prefix_consumed
        target_token = target.token || raise ArgumentError.new("unconsumed compound target has no token")
        actual_target = @session.current_token
        unless actual_target && actual_target.same_occurrence?(target_token)
          @session.reject(target.span, ParseIssueCode::InvalidAssignmentTarget, "compound assignment target is not at the current source position")
        end
        @session.consume_item
      end

      @session.skip_horizontal_and_comments
      actual = @session.current_token
      unless actual && actual.same_occurrence?(operator)
        @session.unsupported(operator.span, "expected a compound assignment operator")
      end

      @plain_assignments.validate_op_assignment_target!(target, operator)
      @session.consume_item
      target_ref = @plain_assignments.publish_op_assignment_target!(target)
      @plain_assignments.skip_rhs_layout
      unless @session.raw_item_at(0)
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an expression after #{operator.value}")
      end
      @transfer_entry_guard.reject_leading_transfer!(context, "compound assignment RHS")

      value = @session.with_nesting(operator.span, "compound assignment RHS") do
        rhs_parser.call(context)
      end
      target_span = @session.span_for(target_ref)
      value_span = @session.span_for(value)
      @session.append(
        SyntaxNodeKind::OpAssign,
        @session.source_span(target_span.start_byte, value_span.end_byte),
        name: stem.not_nil!,
        children: [target_ref, value],
        name_span: operator.span
      )
    end
  end
end
