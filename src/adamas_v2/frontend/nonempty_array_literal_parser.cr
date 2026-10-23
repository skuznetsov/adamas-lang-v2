module AdamasV2
  # Owns an ordinary nonempty bracket list and delegates each element to the
  # existing expression parser. Typed empty arrays keep their separate parser.
  private class NonemptyArrayLiteralParser
    @session : ParseSession
    @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef)
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(@session : ParseSession, @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef))
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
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
            @session.consume_item
            skip_newlines!
            if token = @session.current_token
              if token.kind.right_bracket?
                @session.unsupported(token.span, "empty ordinary arrays are outside the nonempty array slice")
              end
            end

            children = [] of NodeRef
            children << parse_element(context, expression_parse_context)

            loop do
              item = @session.current_item
              if trivia = item.as?(ParseTrivia)
                if trivia.kind.newline?
                  skip_newlines!
                  closing = current_token
                  unless closing.kind.right_bracket?
                    @session.unsupported(closing.span, "newline before an array comma or another element is outside the array slice")
                  end
                  @session.consume_item
                  return array_node(opening, closing, children)
                end
              end

              token = item.as?(ParseToken)
              unless token
                if unsupported = item.as?(ParseUnsupported)
                  @session.unsupported(unsupported.span, "opaque and typed-array forms are outside the ordinary array slice")
                end
                if item
                  @session.unsupported(item.span, "expected ',' or ']' after array element")
                end
                @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected ']' after array literal")
              end

              if token.kind.right_bracket?
                @session.consume_item
                return array_node(opening, token, children)
              end
              unless token.kind.comma?
                @session.unsupported(token.span, "expected ',' or ']' after array element")
              end

              @session.consume_item
              skip_newlines!
              next_item = @session.current_item
              next_token = next_item.as?(ParseToken)
              if next_token && next_token.kind.right_bracket?
                @session.consume_item
                return array_node(opening, next_token, children)
              end
              if next_token && next_token.kind.star?
                @session.unsupported(next_token.span, "array splat elements are outside the nonempty array slice")
              end
              children << parse_element(context, expression_parse_context)
            end
          end
        end
      end
    end

    private def parse_element(context : StatementContext, expression_parse_context : ExpressionParseContext) : NodeRef
      if token = @session.current_token
        if token.kind.star?
          @session.unsupported(token.span, "array splat elements are outside the nonempty array slice")
        end
      end
      @transfer_entry_guard.reject_leading_transfer!(context, "array element")
      @parse_expression.call(context, expression_parse_context)
    end

    private def skip_newlines! : Nil
      while item = @session.current_item
        trivia = item.as?(ParseTrivia)
        break unless trivia && trivia.kind.newline?
        @session.consume_item
      end
    end

    private def current_token : ParseToken
      if token = @session.current_token
        token
      elsif item = @session.current_item
        @session.unsupported(item.span, "expected ']' after array literal")
      else
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected ']' after array literal")
      end
    end

    private def array_node(opening : ParseToken, closing : ParseToken, children : Array(NodeRef)) : NodeRef
      if marker = @session.current_token
        if marker.kind.keyword? && marker.value == "of"
          @session.unsupported(marker.span, "nonempty typed arrays are outside the expression slice")
        end
      end
      @session.append(
        SyntaxNodeKind::NonemptyArrayLiteral,
        @session.source_span(opening.span.start_byte, closing.span.end_byte),
        children: children
      )
    end
  end
end
