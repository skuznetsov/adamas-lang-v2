module AdamasV2
  # Owns the measured flat local/instance-variable multi-assignment
  # production. Targets remain source descriptors until every RHS has parsed,
  # so no provisional syntax nodes enter the arena and the scalar
  # final-target binding transition stays shared with PlainAssignmentParser.
  private class MultiAssignmentParser
    @session : ParseSession
    @plain_assignments : PlainAssignmentParser

    def initialize(@session : ParseSession, @plain_assignments : PlainAssignmentParser)
    end

    def parse(
      first_target : PlainAssignmentTarget,
      context : StatementContext,
      &parse_rhs : StatementContext -> NodeRef
    ) : NodeRef
      @plain_assignments.validate_multi_assignment_target!(first_target)
      targets = [first_target]
      loop do
        @session.skip_horizontal_and_comments
        comma = @session.current_token
        break unless comma && comma.kind.comma?

        @session.consume_item
        skip_target_continuation_layout
        token = @session.current_token
        if token && unsupported_target_continuation?(token)
          @session.unsupported(token.span, "multi-assignment target form is outside the parser slice")
        end
        unless token && (token.kind.underscore? || ContextualNameGrammar.local_assignment_target?(token.kind, token.value) || token.kind.instance_variable?)
          item = @session.current_item
          @session.reject(
            item ? item.span : @session.eof_span,
            ParseIssueCode::InvalidAssignmentTarget,
            "multi-assignment requires plain local, discard, or instance-variable targets after ','"
          )
        end
        target = if token.not_nil!.kind.underscore?
                   PlainAssignmentTarget.discard(token.not_nil!, prefix_consumed: true)
                 elsif token.not_nil!.kind.instance_variable?
                   PlainAssignmentTarget.instance_variable(token.not_nil!, prefix_consumed: true)
                 else
                   PlainAssignmentTarget.local(token.not_nil!, prefix_consumed: true)
                 end
        @plain_assignments.validate_multi_assignment_target!(target)
        @session.consume_item
        targets << target
      end

      if targets.size < 2
        @session.reject(
          first_target.span,
          ParseIssueCode::InvalidAssignmentTarget,
          "multi-assignment requires at least two local or instance-variable targets"
        )
      end

      @session.skip_horizontal_and_comments
      final_target = targets.last || raise ArgumentError.new("multi-assignment target list is empty")
      parts = @plain_assignments.parse_parts(final_target, context, multiple: true) do |_target, _assignment, rhs_context|
        if final_target.kind.instance_variable? && !@session.definition_scope?
          @session.with_bindings(Set(String).new) { yield rhs_context }
        else
          yield rhs_context
        end
      end
      values = [parts.value]

      loop do
        @session.skip_horizontal_and_comments
        comma = @session.current_token
        break unless comma && comma.kind.comma?

        if values.size >= targets.size
          @session.reject(
            comma.span,
            ParseIssueCode::InvalidAssignmentTarget,
            "multiple assignment count mismatch"
          )
        end

        @session.consume_item
        skip_target_continuation_layout
        if item = @session.current_item
          if token = item.as?(ParseToken)
            if token.kind.comma? || token.kind.semicolon?
              @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected a multi-assignment RHS value")
            end
          end
        else
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected a multi-assignment RHS value")
        end
        values << yield(context)
      end

      unless values.size == 1 || values.size == targets.size
        @session.reject(parts.assignment.span, ParseIssueCode::InvalidAssignmentTarget, "multiple assignment count mismatch")
      end

      targets[0...-1].each { |target| @plain_assignments.bind_local_target!(target) }

      target_refs = targets.map { |target| @plain_assignments.publish_multi_assignment_target!(target) }
      children = target_refs + values
      first_span = first_target.span
      last_value_span = @session.span_for(values.last)
      @session.append(
        SyntaxNodeKind::MultiAssign,
        @session.source_span(first_span.start_byte, last_value_span.end_byte),
        children: children,
        multi_assignment_layout: MultiAssignmentLayout.new(targets.size.to_i32, parts.assignment.span)
      )
    end

    private def skip_target_continuation_layout : Nil
      loop do
        @session.skip_horizontal_and_comments
        item = @session.current_item
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.consume_item
      end
    end

    private def unsupported_target_continuation?(token : ParseToken) : Bool
      return true if token.kind.in?(
                       LexTokenKind::ClassVariable,
                       LexTokenKind::Constant,
                       LexTokenKind::DoubleColon,
                       LexTokenKind::Star,
                       LexTokenKind::LeftParen,
                       LexTokenKind::LeftBracket,
                     )

      return false unless token.kind.instance_variable? || ContextualNameGrammar.local_assignment_target?(token.kind, token.value)
      continuation = @session.peek_after_ignored(1)
      if following = continuation.as?(ParseToken)
        following.kind.in?(LexTokenKind::Dot, LexTokenKind::LeftBracket)
      elsif unsupported = continuation.as?(ParseUnsupported)
        unsupported.span.start_byte < @session.revision.byte_size &&
          @session.revision.byte_at(unsupported.span.start_byte) == '['.ord.to_u8
      else
        false
      end
    end
  end
end
