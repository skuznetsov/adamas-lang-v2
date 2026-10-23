module AdamasV2
  # Shared grammar for prefix while/until loops. Hosts provide only their
  # existing condition, separator, and statement-body continuations.
  private class PrefixLoopParser
    @session : ParseSession
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(@session : ParseSession)
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def parse(
      keyword : ParseToken,
      condition_context : StatementContext,
      body_context : StatementContext,
      body_slot : StatementSlot,
      condition_expression : ExpressionContinuation,
      consume_separators : Proc(Bool),
      parse_body : Proc(StatementContext, StatementSlot, Array(NodeRef)),
    ) : NodeRef
      unless keyword.kind.keyword? && keyword.value.in?("while", "until")
        @session.reject(keyword.span, ParseIssueCode::UnexpectedToken, "expected while or until")
      end

      @session.consume_item
      @session.with_nesting(keyword.span, keyword.value) do
        @transfer_entry_guard.reject_leading_transfer!(condition_context, "condition")
        condition = condition_expression.call(condition_context)
        unless consume_separators.call
          item = @session.current_item
          @session.unsupported(
            item ? item.span : @session.eof_span,
            "prefix loop condition must be followed by a control separator"
          )
        end

        statements = parse_body.call(body_context, body_slot)
        ending = consume_end!(keyword.value)
        complete_span = @session.source_span(keyword.span.start_byte, ending.span.end_byte)
        body = body_node(statements, ending.span.start_byte)
        kind = keyword.value == "until" ? SyntaxNodeKind::Until : SyntaxNodeKind::While

        @session.append(
          kind,
          complete_span,
          children: [condition, body]
        )
      end
    end

    private def body_node(statements : Array(NodeRef), empty_anchor : Int64) : NodeRef
      return statements.first if statements.size == 1
      if statements.size > 1
        first_span = @session.span_for(statements.first)
        last_span = @session.span_for(statements.last)
        return @session.append(
          SyntaxNodeKind::Expressions,
          @session.source_span(first_span.start_byte, last_span.end_byte),
          children: statements
        )
      end
      @session.append(SyntaxNodeKind::Nop, @session.source_span(empty_anchor, empty_anchor))
    end

    private def consume_end!(construct : String) : ParseToken
      token = @session.current_token
      if token && token.kind.keyword? && token.value == "end"
        @session.consume_item.as(ParseToken)
      elsif token
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      else
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' to close #{construct}")
      end
    end
  end
end
