module AdamasV2
  # Owns ordinary nonempty tuple braces and separators while delegating each
  # element to the existing expression parser.
  private class TupleLiteralParser
    @session : ParseSession
    @parse_expression : Proc(StatementContext, NodeRef)

    def initialize(@session : ParseSession, @parse_expression : Proc(StatementContext, NodeRef))
    end

    def parse(opening : ParseToken, context : StatementContext) : NodeRef
      unless opening.kind.left_brace?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected '{' before tuple literal")
      end
      if opening.span.end_byte < @session.revision.byte_size &&
         @session.revision.byte_at(opening.span.end_byte) == '{'.ord.to_u8
        @session.unsupported(opening.span, "contiguous '{{' is Crystal macro syntax, outside ordinary tuple literals")
      end

      @session.with_brace_call_block_tokens do
        @session.with_nesting(opening.span, "tuple literal") do
          @session.consume_item
          skip_newlines!
          children = [] of NodeRef
          children << parse_element(context)

          loop do
            item = @session.current_item
            if trivia = item.as?(ParseTrivia)
              if trivia.kind.newline?
                skip_newlines!
                closing = current_token
                unless closing.kind.right_brace?
                  @session.unsupported(closing.span, "newline before a tuple comma or another element is outside the tuple slice")
                end
                @session.consume_item
                return tuple_node(opening, closing, children)
              end
            end

            token = item.as?(ParseToken)
            unless token
              if unsupported = item.as?(ParseUnsupported)
                @session.unsupported(unsupported.span, "hash and named-tuple forms are outside the ordinary tuple slice")
              end
              if item
                @session.unsupported(item.span, "expected ',' or '}' after tuple element")
              end
              @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected '}' after tuple literal")
            end

            if token.kind.right_brace?
              @session.consume_item
              return tuple_node(opening, token, children)
            end
            unless token.kind.comma?
              if token.kind.fat_arrow? || token.kind.colon?
                @session.unsupported(token.span, "hash and named-tuple forms are outside the ordinary tuple slice")
              end
              @session.unsupported(token.span, "expected ',' or '}' after tuple element")
            end

            @session.consume_item
            skip_newlines!
            next_item = @session.current_item
            next_token = next_item.as?(ParseToken)
            if next_token && next_token.kind.right_brace?
              @session.consume_item
              return tuple_node(opening, next_token, children)
            end
            if next_token && next_token.kind.star?
              @session.unsupported(next_token.span, "tuple splat elements are outside this slice")
            end
            children << parse_element(context)
          end
        end
      end
    end

    private def parse_element(context : StatementContext) : NodeRef
      if token = @session.current_token
        if token.kind.star?
          @session.unsupported(token.span, "tuple splat elements are outside this slice")
        end
      end
      @parse_expression.call(context)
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
        @session.unsupported(item.span, "expected '}' after tuple literal")
      else
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected '}' after tuple literal")
      end
    end

    private def tuple_node(opening : ParseToken, closing : ParseToken, children : Array(NodeRef)) : NodeRef
      @session.append(
        SyntaxNodeKind::TupleLiteral,
        @session.source_span(opening.span.start_byte, closing.span.end_byte),
        children: children
      )
    end
  end
end
