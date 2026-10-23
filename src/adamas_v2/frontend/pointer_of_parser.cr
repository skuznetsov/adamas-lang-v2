module AdamasV2
  # Parses Crystal's unary pointerof(expression) atom. Expression precedence and
  # operand capabilities remain owned by the shared ExpressionParser callback.
  private class PointerOfParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse(
      keyword : ParseToken,
      context : StatementContext,
      &parse_operand : StatementContext -> NodeRef
    ) : NodeRef
      unless keyword.kind.keyword? && keyword.value == "pointerof"
        @session.reject(keyword.span, ParseIssueCode::UnexpectedToken, "expected pointerof")
      end

      actual = @session.current_token
      unless actual && actual.same_occurrence?(keyword)
        @session.reject(keyword.span, ParseIssueCode::UnexpectedToken, "pointerof keyword is not at the current source position")
      end

      @session.consume_item
      @session.skip_horizontal_space
      # Do not let current_token skip a comment here: Pin's pointerof opener
      # accepts only same-line horizontal space before `(`.
      opening = @session.raw_item_at(0).as?(ParseToken)
      unless opening && opening.kind.left_paren?
        item = @session.current_item
        range = item.try(&.span) || @session.eof_span
        @session.reject(range, ParseIssueCode::UnexpectedToken, "expected '(' after pointerof")
      end

      @session.consume_item
      skip_parenthesized_layout
      if self_token = @session.current_token
        if self_token.kind.keyword? && self_token.value == "self"
          @session.reject(self_token.span, ParseIssueCode::UnexpectedToken, "can't take address of self")
        end
      end

      operand = parse_operand.call(context)
      skip_parenthesized_layout
      closing = @session.current_token
      unless closing && closing.kind.right_paren?
        item = @session.current_item
        range = item.try(&.span) || @session.eof_span
        @session.reject(range, ParseIssueCode::ExpectedRightParen, "expected ')' after pointerof operand")
      end

      @session.consume_item
      @session.append(
        SyntaxNodeKind::PointerOf,
        @session.source_span(keyword.span.start_byte, closing.span.end_byte),
        children: [operand]
      )
    end

    private def skip_parenthesized_layout : Nil
      loop do
        @session.skip_horizontal_and_comments
        trivia = @session.raw_item_at(0).as?(ParseTrivia)
        break unless trivia && trivia.kind.newline?
        @session.consume_item
      end
    end
  end
end
