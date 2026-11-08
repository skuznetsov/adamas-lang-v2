module AdamasV2
  # Shares the nonempty brace entry between tuple and ordinary hash literals.
  # The first parsed expression and the next real token determine the grammar.
  private class BraceLiteralParser
    @session : ParseSession
    @types : TypeParser
    @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef)
    @tuples : TupleLiteralParser
    @hashes : NonemptyHashLiteralParser
    @transfer_entry_guard : CommonTransferEntryGuard

    def initialize(
      @session : ParseSession,
      @types : TypeParser,
      @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef),
    )
      @tuples = TupleLiteralParser.new(@session, @parse_expression)
      @hashes = NonemptyHashLiteralParser.new(@session, @types, @parse_expression)
      @transfer_entry_guard = CommonTransferEntryGuard.new(@session)
    end

    def parse(
      opening : ParseToken,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      type_headed_collection : Bool = false,
    ) : NodeRef
      unless opening.kind.left_brace?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected '{' before brace literal")
      end
      if opening.span.end_byte < @session.revision.byte_size &&
         @session.revision.byte_at(opening.span.end_byte) == '{'.ord.to_u8
        @session.unsupported(opening.span, "contiguous '{{' is Crystal macro syntax, outside ordinary brace literals")
      end

      @session.with_common_brace_fat_arrow_tokens do
        @session.with_brace_call_block_tokens do
          @session.with_nesting(opening.span, "brace literal") do
            @session.consume_item
            skip_newlines!(context)
            @session.skip_horizontal_and_comments
            first = parse_element(context, expression_parse_context, type_headed_collection)
            dispatch_after_first(opening, first, context, expression_parse_context, type_headed_collection)
          end
        end
      end
    end

    private def dispatch_after_first(
      opening : ParseToken,
      first : NodeRef,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      type_headed_collection : Bool,
    ) : NodeRef
      item = @session.current_item
      if trivia = item.as?(ParseTrivia)
        if trivia.kind.newline?
          return @tuples.parse_after_first(opening, first, context, expression_parse_context)
        end
      end

      token = item.as?(ParseToken)
      unless token
        if unsupported = item.as?(ParseUnsupported)
          @session.unsupported(unsupported.span, "opaque or unsupported syntax inside a brace literal is outside this slice")
        end
        if item
          @session.unsupported(item.span, "expected a hash arrow, tuple comma, or closing brace after the first brace element")
        end
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected '}' after brace literal")
      end

      if token.kind.fat_arrow?
        return @hashes.parse_after_first(
          opening,
          first,
          context,
          expression_parse_context,
          type_headed_collection: type_headed_collection
        )
      end
      if token.kind.colon?
        if type_headed_collection
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "named tuple syntax is invalid in a type-headed collection literal")
        end
        @session.unsupported(token.span, "named tuples are outside the ordinary brace-literal slice")
      end

      @tuples.parse_after_first(opening, first, context, expression_parse_context)
    end

    private def parse_element(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
      type_headed_collection : Bool,
    ) : NodeRef
      if token = @session.expression_start_item(context).as?(ParseToken)
        reject_adjacent_named_tuple_label!(token, type_headed_collection)
        if token.kind.right_brace?
          if type_headed_collection
            @session.reject(token.span, ParseIssueCode::ExpectedExpression, "type-headed collection literals require a nonempty brace body")
          end
          @session.unsupported(token.span, "empty ordinary braces are outside the nonempty brace-literal slice")
        end
        if token.kind.star?
          @session.unsupported(token.span, "brace-literal splats are outside this slice")
        end
      end
      @transfer_entry_guard.reject_leading_transfer!(context, "brace element")
      @parse_expression.call(context, expression_parse_context)
    end

    private def reject_adjacent_named_tuple_label!(key : ParseToken, type_headed_collection : Bool) : Nil
      return unless key.kind.identifier? || key.kind.constant?

      colon_start = key.span.end_byte
      return if colon_start >= @session.revision.byte_size
      return unless @session.revision.byte_at(colon_start) == ':'.ord.to_u8

      colon_end = colon_start + 1
      if colon_end < @session.revision.byte_size && @session.revision.byte_at(colon_end) == ':'.ord.to_u8
        return
      end

      if type_headed_collection
        @session.reject(
          @session.source_span(colon_start, colon_end),
          ParseIssueCode::UnexpectedToken,
          "named tuple syntax is invalid in a type-headed collection literal"
        )
      end
      @session.unsupported(@session.source_span(colon_start, colon_end), "named tuples are outside the ordinary brace-literal slice")
    end

    private def skip_newlines!(context : StatementContext) : Nil
      while item = @session.expression_start_item(context)
        trivia = item.as?(ParseTrivia)
        break unless trivia && trivia.kind.newline?
        @session.consume_item
      end
    end
  end
end
