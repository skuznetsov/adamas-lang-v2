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
      parse_until(statements, construct, StatementContext::MethodBody, slot, StatementBodyTerminator::EndKeyword)
    end

    def parse_until_right_brace(
      statements : StatementContinuation,
      construct : String,
      context : StatementContext,
      slot : StatementSlot,
    ) : Array(NodeRef)
      parse_until(statements, construct, context, slot, StatementBodyTerminator::RightBrace)
    end

    private def parse_until(
      statements : StatementContinuation,
      construct : String,
      context : StatementContext,
      slot : StatementSlot,
      terminator : StatementBodyTerminator,
    ) : Array(NodeRef)
      result = [] of NodeRef
      consume_separators
      loop do
        @session.skip_horizontal_and_comments
        item = @session.current_item
        break unless item
        if token = item.as?(ParseToken)
          break if terminates?(token, terminator)
          if token.kind.keyword? && token.value.in?("else", "elsif", "then", "end")
            @session.reject(token.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{token.value}")
          end
        end

        result << statements.call(context, slot)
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
          elsif terminates?(item, terminator)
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

    private def terminates?(token : ParseToken, terminator : StatementBodyTerminator) : Bool
      case terminator
      when .end_keyword?
        token.kind.keyword? && token.value == "end"
      when .right_brace?
        token.kind.right_brace?
      else
        false
      end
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
