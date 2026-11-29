module AdamasV2
  private class RespondsToPredicateParser
    def initialize(@session : ParseSession)
      @list_elements = ArrayLiteralElementsParser.new(@session,
        ->(_context : StatementContext, _expression_context : ExpressionParseContext) do
          append_symbol(consume_selector("expected an identifier symbol in the responds_to? selector list"))
        end)
    end

    def parse_after(receiver : NodeRef, keyword : ParseToken, context : StatementContext,
                    expression_context : ExpressionParseContext) : NodeRef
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
        operand = append_symbol(selector)
        finish = item.span.end_byte
      elsif @session.language_profile.experimental_adamas? && (bracket = list_opening)
        if bracket.span.start_byte == keyword.span.end_byte
          @session.reject(bracket.span, ParseIssueCode::UnexpectedToken, "expected a space before the responds_to? selector list")
        end
        operand = parse_list(bracket, context, expression_context)
        finish = @session.span_for(operand).end_byte
      else
        selector = consume_selector
        operand = append_symbol(selector)
        finish = selector.span.end_byte
      end

      span = @session.source_span(receiver_node.span.start_byte, finish)
      @session.append(SyntaxNodeKind::RespondsToPredicate, span, children: [receiver, operand])
    end

    private def list_opening : ParseToken?
      @session.with_scan_decision(LexScanDecision::NonemptyArray) do
        token = @session.peek_after_ignored(0).as?(ParseToken)
        token if token && token.kind.left_bracket?
      end
    end

    private def parse_list(opening : ParseToken, context : StatementContext, expression_context : ExpressionParseContext) : NodeRef
      @session.with_scan_decision(LexScanDecision::NonemptyArray) do
        @session.with_symbol_literals do
          @session.with_nesting(opening.span, "responds_to? selector list") do
            parsed = @list_elements.parse_nonempty(opening, context, expression_context)
            span = @session.source_span(opening.span.start_byte, parsed.closing.span.end_byte)
            @session.append(SyntaxNodeKind::NonemptyArrayLiteral, span, children: parsed.children)
          end
        end
      end
    end

    private def append_symbol(selector : ParseToken) : NodeRef
      @session.append(SyntaxNodeKind::SymbolLiteral, selector.span, value: selector.value)
    end

    private def consume_selector(message : String = "responds_to? requires one identifier symbol") : ParseToken
      @session.with_symbol_literals do
        item = @session.current_item
        unless item.is_a?(ParseToken) && item.kind.symbol_literal?
          @session.unsupported(item.try(&.span) || @session.eof_span, message)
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
