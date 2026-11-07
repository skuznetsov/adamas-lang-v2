module AdamasV2
  # Shared statement/separator loops. Callers own context-specific dispatch,
  # terminators, and separator bookkeeping.
  private class StatementBodyParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def consume_opening_separators(context : StatementContext = StatementContext::MethodBody) : Nil
      consume_separators(context, false)
    end

    def parse_until_end(
      statements : StatementContinuation,
      construct : String,
      context : StatementContext,
      slot : StatementSlot,
      allow_adjacent_statements : Bool = false,
    ) : Array(NodeRef)
      parse_until(
        statements,
        construct,
        context,
        slot,
        StatementBodyTerminator::EndKeyword,
        nil,
        allow_adjacent_statements
      ).statements
    end

    def parse_until_exception_boundary(
      statements : StatementContinuation,
      construct : String,
      context : StatementContext,
      slot : StatementSlot,
    ) : StatementSequence
      parse_until(
        statements,
        construct,
        context,
        slot,
        StatementBodyTerminator::EndKeyword,
        ["rescue", "else", "ensure"]
      )
    end

    def parse_until_right_brace(
      statements : StatementContinuation,
      construct : String,
      context : StatementContext,
      slot : StatementSlot,
    ) : Array(NodeRef)
      parse_until(statements, construct, context, slot, StatementBodyTerminator::RightBrace).statements
    end

    # Macro control bodies use the ordinary statement loop and separator
    # policy, with the enclosing immutable expression context supplied to
    # each statement callback. The callback adapts into the same shared loop
    # used by methods, blocks, and control bodies.
    def parse_until_macro_control_close(
      statements : ContextualStatementContinuation,
      construct : String,
      context : StatementContext,
      slot : StatementSlot,
      expression_context : ExpressionParseContext,
    ) : StatementSequence
      continuation = ->(statement_context : StatementContext, statement_slot : StatementSlot) do
        statements.call(statement_context, statement_slot, expression_context)
      end
      parse_until(continuation, construct, context, slot, StatementBodyTerminator::MacroControlClose)
    end

    def parse_control_sequence(
      stop_words : Array(String),
      statements : StatementContinuation,
      context : StatementContext,
      slot : StatementSlot,
      unexpected_trivia_message : String,
      same_line_message : String,
      other_form_message : String,
      &consume_separators : -> Bool
    ) : Array(NodeRef)
      parse_control_sequence_result(
        stop_words,
        statements,
        context,
        slot,
        unexpected_trivia_message,
        same_line_message,
        other_form_message
      ) { yield }.statements
    end

    def parse_control_sequence_result(
      stop_words : Array(String),
      statements : StatementContinuation,
      context : StatementContext,
      slot : StatementSlot,
      unexpected_trivia_message : String,
      same_line_message : String,
      other_form_message : String,
      &consume_separators : -> Bool
    ) : StatementSequence
      parse_sequence(
        statements,
        context,
        slot,
        nil,
        stop_words,
        false,
        unexpected_trivia_message,
        same_line_message,
        other_form_message
      ) { yield }
    end

    private def parse_until(
      statements : StatementContinuation,
      construct : String,
      context : StatementContext,
      slot : StatementSlot,
      terminator : StatementBodyTerminator,
      stop_words : Array(String)? = nil,
      allow_adjacent_statements : Bool = false,
    ) : StatementSequence
      symbol_expression_entry = symbol_expression_entry?(context, slot)
      # MethodParser has already consumed the required header separator before
      # entering this loop. Call-block opening separators are handled by the
      # separate, ordinary-scan path above.
      consume_separators(context, symbol_expression_entry)
      parse_sequence(
        statements,
        context,
        slot,
        terminator,
        stop_words,
        symbol_expression_entry,
        "unexpected trivia after #{construct} statement",
        "same-line #{construct} body syntax is outside the SourceSpan slice",
        "#{construct} body syntax is outside the SourceSpan slice",
        allow_adjacent_statements
      ) do
        consume_separators(context, symbol_expression_entry)
        true
      end
    end

    private def parse_sequence(
      statements : StatementContinuation,
      context : StatementContext,
      slot : StatementSlot,
      terminator : StatementBodyTerminator?,
      stop_words : Array(String)?,
      symbol_expression_entry : Bool,
      unexpected_trivia_message : String,
      same_line_message : String,
      other_form_message : String,
      allow_adjacent_statements : Bool = false,
      &consume_separators : -> Bool
    ) : StatementSequence
      result = [] of NodeRef
      loop do
        if symbol_expression_entry
          @session.skip_horizontal_and_comments
        end
        item = statement_entry_item(context, slot)
        break unless item
        if token = item.as?(ParseToken)
          break if terminates?(token, terminator, stop_words)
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
            yield
          else
            @session.unsupported(item.span, unexpected_trivia_message)
          end
        when ParseToken
          if item.kind.semicolon?
            yield
          elsif terminates?(item, terminator, stop_words)
            break
          elsif allow_adjacent_statements
            yield
          elsif stop_words && item.kind.keyword? && item.value.in?("else", "elsif", "then", "end")
            @session.reject(item.span, ParseIssueCode::UnexpectedToken, "unexpected keyword #{item.value}")
          else
            @session.unsupported(item.span, same_line_message)
          end
        else
          @session.unsupported(item.span, other_form_message)
        end
      end
      StatementSequence.new(result, @session.current_item)
    end

    private def terminates?(
      token : ParseToken,
      terminator : StatementBodyTerminator?,
      stop_words : Array(String)?,
    ) : Bool
      if stop_words && token.kind.keyword? && stop_words.includes?(token.value)
        return true
      end
      return false unless terminator

      case terminator
      when .end_keyword?
        token.kind.keyword? && token.value == "end"
      when .right_brace?
        token.kind.right_brace?
      when .macro_control_close?
        token.kind.macro_control_close?
      else
        false
      end
    end

    private def statement_entry_item(context : StatementContext, slot : StatementSlot) : ParseEvent?
      @session.expression_start_item(context, symbol_expression_entry?(context, slot))
    end

    private def symbol_expression_entry?(context : StatementContext, slot : StatementSlot) : Bool
      context.method_body? && slot != StatementSlot::CallBlockBody
    end

    private def consume_separators(
      context : StatementContext,
      symbol_expression_entry : Bool,
    ) : Nil
      loop do
        @session.skip_horizontal_and_comments
        item = @session.expression_start_item(context, symbol_expression_entry)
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
