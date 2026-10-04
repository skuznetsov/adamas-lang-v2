module AdamasV2
  # Shared statement/separator loop for method and call-block bodies. The caller
  # owns the matching closing keyword and supplies context-specific dispatch.
  private class StatementBodyParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def consume_opening_separators : Nil
      consume_separators
    end

    def parse_until_end(statements : StatementContinuation, construct : String, slot : StatementSlot) : Array(NodeRef)
      result = [] of NodeRef
      loop do
        @session.skip_horizontal_and_comments
        item = @session.current_item
        break unless item
        if token = item.as?(ParseToken)
          break if token.kind.keyword? && token.value == "end"
          if token.kind.keyword? && token.value.in?("else", "elsif", "then")
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{token.value}")
          end
        end

        result << statements.call(StatementContext::MethodBody, slot)
        @session.skip_horizontal_and_comments
        case item = @session.current_item
        when nil
          break
        when ParseTrivia
          if item.kind.newline?
            consume_separators
          else
            @session.unsupported(item.span, "unexpected trivia after #{construct} statement")
          end
        when ParseToken
          if item.kind.semicolon?
            consume_separators
          elsif item.kind.keyword? && item.value == "end"
            break
          else
            @session.unsupported(item.span, "same-line #{construct} body syntax is outside the SourceSpan slice")
          end
        else
          @session.unsupported(item.span, "#{construct} body syntax is outside the SourceSpan slice")
        end
      end
      result
    end

    private def consume_separators : Nil
      loop do
        @session.skip_horizontal_and_comments
        item = @session.current_item
        case item
        when ParseTrivia
          if item.kind.newline?
            @session.consume_item
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            @session.consume_item
          else
            break
          end
        else
          break
        end
      end
    end
  end
end
