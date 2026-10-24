module AdamasV2
  # Owns ordinary nonempty arrays and delegates their source-ordered contents
  # to the common bracket parser. A typed suffix is a separate production.
  private class NonemptyArrayLiteralParser
    @session : ParseSession
    @elements : ArrayLiteralElementsParser
    @typed_suffix : TypedArraySuffixParser

    def initialize(
      @session : ParseSession,
      parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef),
      types : TypeParser,
    )
      @elements = ArrayLiteralElementsParser.new(@session, parse_expression)
      @typed_suffix = TypedArraySuffixParser.new(@session, types)
    end

    def parse(
      opening : ParseToken,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      unless opening.kind.left_bracket?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected '[' before array literal")
      end

      @session.with_scan_decision(LexScanDecision::NonemptyArray) do
        @session.with_brace_call_block_tokens do
          @session.with_nesting(opening.span, "nonempty array literal") do
            parsed = @elements.parse_nonempty(opening, context, expression_parse_context)
            if token = @session.current_token
              if token.kind.keyword? && token.value == "of"
                @typed_suffix.parse(opening, parsed.closing, parsed.children)
              else
                ordinary_array_node(opening, parsed)
              end
            else
              ordinary_array_node(opening, parsed)
            end
          end
        end
      end
    end

    private def ordinary_array_node(opening : ParseToken, parsed : ArrayLiteralElements) : NodeRef
      @session.append(
        SyntaxNodeKind::NonemptyArrayLiteral,
        @session.source_span(opening.span.start_byte, parsed.closing.span.end_byte),
        children: parsed.children
      )
    end
  end
end
