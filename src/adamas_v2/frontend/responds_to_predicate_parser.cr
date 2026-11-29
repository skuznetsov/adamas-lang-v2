module AdamasV2
  private class RespondsToPredicateParser
    def initialize(@session : ParseSession)
    end

    def parse_after(receiver : NodeRef, keyword : ParseToken) : NodeRef
      receiver_node = @session.node_for(receiver)
      unless ExpressionGrammar.ordinary_expression_kind?(receiver_node.kind)
        @session.unsupported(keyword.span, "responds_to? requires an explicit receiver")
      end

      @session.consume_item
      opening = @session.peek_after_ignored(0).as?(ParseToken)
      if opening && opening.kind.left_paren?
        unless opening.span.start_byte == keyword.span.end_byte
          @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected '(' immediately after responds_to?")
        end
        @session.consume_item
        skip_newlines
        selector = consume_selector
        skip_newlines
        item = @session.current_item
        unless item.is_a?(ParseToken) && item.kind.right_paren?
          @session.reject(item.try(&.span) || @session.eof_span, ParseIssueCode::ExpectedRightParen,
            "expected ')' after responds_to? selector")
        end
        @session.consume_item
        finish = item.span.end_byte
      else
        selector = consume_selector
        finish = selector.span.end_byte
      end

      span = @session.source_span(receiver_node.span.start_byte, finish)
      symbol = @session.append(SyntaxNodeKind::SymbolLiteral, selector.span, value: selector.value)
      @session.append(SyntaxNodeKind::RespondsToPredicate, span, children: [receiver, symbol])
    end

    private def consume_selector : ParseToken
      @session.with_symbol_literals do
        item = @session.current_item
        unless item.is_a?(ParseToken) && item.kind.symbol_literal?
          @session.unsupported(item.try(&.span) || @session.eof_span, "responds_to? requires one identifier symbol")
        end
        @session.consume_item
        item
      end
    end

    private def skip_newlines : Nil
      while @session.current_item.as?(ParseTrivia).try(&.kind.newline?)
        @session.consume_item
      end
    end
  end
end
