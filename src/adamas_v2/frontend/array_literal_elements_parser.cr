module AdamasV2
  # Source-ordered, nonempty bracket contents shared by ordinary arrays and
  # typed arrays. The owner decides what node follows the closing bracket.
  private struct ArrayLiteralElements
    getter children : Array(NodeRef)
    getter closing : ParseToken

    def initialize(children : Array(NodeRef), @closing : ParseToken)
      @children = children.dup
    end

    def children : Array(NodeRef)
      @children.dup
    end
  end

  private class ArrayLiteralElementsParser
    @session : ParseSession
    @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef)
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(@session : ParseSession, @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef))
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def parse_nonempty(
      opening : ParseToken,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : ArrayLiteralElements
      unless opening.kind.left_bracket?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected '[' before array literal")
      end

      @session.consume_item
      skip_newlines!(context)
      if token = @session.expression_start_item(context).as?(ParseToken)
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
            skip_newlines!(context)
            closing = current_token
            unless closing.kind.right_bracket?
              @session.unsupported(closing.span, "newline before an array comma or another element is outside the array slice")
            end
            @session.consume_item
            return ArrayLiteralElements.new(children, closing)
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
          return ArrayLiteralElements.new(children, token)
        end
        unless token.kind.comma?
          @session.unsupported(token.span, "expected ',' or ']' after array element")
        end

        @session.consume_item
        skip_newlines!(context)
        next_item = @session.expression_start_item(context)
        next_token = next_item.as?(ParseToken)
        if next_token && next_token.kind.right_bracket?
          @session.consume_item
          return ArrayLiteralElements.new(children, next_token)
        end
        if next_token && next_token.kind.star?
          @session.unsupported(next_token.span, "array splat elements are outside the nonempty array slice")
        end
        children << parse_element(context, expression_parse_context)
      end
    end

    private def parse_element(context : StatementContext, expression_parse_context : ExpressionParseContext) : NodeRef
      if token = @session.expression_start_item(context).as?(ParseToken)
        if token.kind.star?
          @session.unsupported(token.span, "array splat elements are outside the nonempty array slice")
        end
      end
      @transfer_entry_guard.reject_leading_transfer!(context, "array element")
      @parse_expression.call(context, expression_parse_context)
    end

    private def skip_newlines!(context : StatementContext) : Nil
      while item = @session.expression_start_item(context)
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
  end
end
