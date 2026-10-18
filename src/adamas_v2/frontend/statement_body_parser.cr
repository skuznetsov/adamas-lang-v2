module AdamasV2
  # Shared statement/separator loop for method and call-block bodies. The caller
  # owns the matching closing keyword and supplies context-specific dispatch.
  private class StatementBodyParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def consume_opening_separators : Nil
      consume_separators(false)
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
      symbol_expression_entry = symbol_expression_entry?(context, slot)
      # MethodParser has already consumed the required header separator before
      # entering this loop. Call-block opening separators are handled by the
      # separate, ordinary-scan path above.
      consume_separators(symbol_expression_entry, initial_entry: true)
      loop do
        @session.skip_horizontal_and_comments
        item = statement_entry_item(context, slot)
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
            consume_separators(symbol_expression_entry)
          else
            @session.unsupported(item.span, "unexpected trivia after #{construct} statement")
          end
        when ParseToken
          if item.kind.semicolon?
            consume_separators(symbol_expression_entry)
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

    private def statement_entry_item(context : StatementContext, slot : StatementSlot) : ParseEvent?
      if symbol_expression_entry?(context, slot)
        @session.expression_start_item(context)
      else
        @session.current_item
      end
    end

    private def symbol_expression_entry?(context : StatementContext, slot : StatementSlot) : Bool
      context.method_body? && slot != StatementSlot::CallBlockBody
    end

    private def consume_separators(symbol_expression_entry : Bool, initial_entry : Bool = false) : Nil
      separated = false
      loop do
        @session.skip_horizontal_and_comments
        item = if symbol_expression_entry && (separated || initial_entry)
                 @session.expression_start_item(StatementContext::MethodBody)
               else
                 @session.current_item
               end
        case item
        when ParseTrivia
          if item.kind.newline?
            @session.consume_item
            separated = true
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            @session.consume_item
            separated = true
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
