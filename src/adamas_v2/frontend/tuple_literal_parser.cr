module AdamasV2
  # Owns ordinary nonempty tuple separators while delegating each element to
  # the existing expression parser. Brace ownership is shared by the common
  # brace dispatcher.
  private class TupleLiteralParser
    @session : ParseSession
    @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef)
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(@session : ParseSession, @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef))
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def parse_after_first(
      opening : ParseToken,
      first : NodeRef,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      children = [first]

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
        skip_expression_newlines!(context)
        next_item = @session.expression_start_item(context)
        next_token = next_item.as?(ParseToken)
        if next_token && next_token.kind.right_brace?
          @session.consume_item
          return tuple_node(opening, next_token, children)
        end
        if next_token && next_token.kind.star?
          @session.unsupported(next_token.span, "tuple splat elements are outside this slice")
        end
        children << parse_element(context, expression_parse_context)
      end
    end

    private def parse_element(context : StatementContext, expression_parse_context : ExpressionParseContext) : NodeRef
      if token = @session.expression_start_item(context).as?(ParseToken)
        if token.kind.star?
          @session.unsupported(token.span, "tuple splat elements are outside this slice")
        end
      end
      @transfer_entry_guard.reject_leading_transfer!(context, "tuple element")
      @parse_expression.call(context, expression_parse_context)
    end

    private def skip_expression_newlines!(context : StatementContext) : Nil
      while item = @session.expression_start_item(context)
        trivia = item.as?(ParseTrivia)
        break unless trivia && trivia.kind.newline?
        @session.consume_item
      end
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
