module AdamasV2
  # The common low-precedence range grammar. Endpoint expressions are parsed
  # by the caller's existing parse_or callback so nested contexts share the
  # same session, delimiter state, and ordinary expression rules.
  private class RangeExpressionParser
    @session : ParseSession
    @materialize : Proc(ExpressionValue, ExpressionParseContext, NodeRef)
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(@session : ParseSession, @materialize : Proc(ExpressionValue, ExpressionParseContext, NodeRef))
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def parse(
      context : StatementContext,
      expression_context : ExpressionParseContext,
      &parse_endpoint : -> ExpressionValue
    ) : ExpressionValue
      # The first token is still at an expression boundary. A leading slash
      # must be classified in operand position before the default scanner can
      # demand it as division or an unsupported token.
      initial_operator = range_operator?(@session.expression_start_item(context).as?(ParseToken))
      endpoint = if initial_operator
                   nil
                 else
                   yield
                 end
      return endpoint.not_nil! unless range_operator?(@session.current_token)

      left = if endpoint
               @materialize.call(endpoint.not_nil!, expression_context)
             else
               operator = @session.current_token.not_nil!
               nop_at(operator.span.start_byte)
             end

      loop do
        operator = @session.current_token
        break unless range_operator?(operator)
        operator = operator.not_nil!
        @session.consume_item
        @transfer_entry_guard.reject_direct_transfer_expression!(left, "range receiver")

        right = if endpoint_terminator?(@session.current_item)
                  nop_at(operator.span.end_byte)
                else
                  @transfer_entry_guard.reject_leading_transfer!(context, "range endpoint")
                  @materialize.call(yield, expression_context)
                end

        left_span = @session.span_for(left)
        right_span = @session.span_for(right)
        left = @session.append(
          SyntaxNodeKind::RangeLiteral,
          @session.source_span(left_span.start_byte, right_span.end_byte),
          value: operator.value,
          children: [left, right]
        )
        break unless range_operator?(@session.current_token)
      end

      ExpressionValue.node(left)
    end

    private def range_operator?(token : ParseToken?) : Bool
      token.try(&.kind.in?(LexTokenKind::InclusiveRangeDelimiter, LexTokenKind::ExclusiveRangeDelimiter)) == true
    end

    private def endpoint_terminator?(item : ParseEvent?) : Bool
      case item
      when ParseTrivia
        item.kind.newline?
      when ParseToken
        item.kind.in?(
          LexTokenKind::RightParen,
          LexTokenKind::RightBracket,
          LexTokenKind::RightBrace,
          LexTokenKind::Comma,
          LexTokenKind::Semicolon,
          LexTokenKind::FatArrow
        ) || range_keyword_terminator?(item)
      when nil
        true
      else
        false
      end
    end

    private def range_keyword_terminator?(token : ParseToken) : Bool
      token.kind.keyword? &&
        token.value.in?("do", "end", "else", "elsif", "when", "in", "rescue", "ensure", "then") &&
        !@session.keyword_colon_space_follows?(token)
    end

    private def nop_at(byte : Int64) : NodeRef
      @session.append(SyntaxNodeKind::Nop, @session.source_span(byte, byte))
    end
  end
end
