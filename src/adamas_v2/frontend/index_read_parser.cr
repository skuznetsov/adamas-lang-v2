module AdamasV2
  # Parses one source-owned bracket read after an already parsed receiver.
  # The expression callback keeps index contents in the existing expression
  # grammar and binding context.
  private class IndexReadParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse_after(receiver : NodeRef, &parse_index : -> NodeRef) : NodeRef?
      opening = @session.current_token
      return nil unless opening && opening.kind.left_bracket?

      receiver_span = @session.span_for(receiver)
      unless receiver_span.end_byte == opening.span.start_byte
        @session.unsupported(opening.span, "index opener must immediately follow its receiver")
      end

      @session.consume_item
      @session.with_nesting(opening.span, "index read") do
        advance_syntax_trivia
        if token = @session.current_token
          if token.kind.right_bracket?
            if suffix = @session.peek_after_ignored(1).as?(ParseToken)
              if suffix.kind.question? && suffix.span.start_byte == token.span.end_byte
                @session.reject(token.span, ParseIssueCode::ExpectedExpression, "safe index read requires one index expression")
              end
            end
            @session.unsupported(token.span, "empty index argument calls are outside the index-read slice")
          end
        else
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an index expression")
        end

        index = yield
        advance_syntax_trivia
        closing = @session.current_token
        if separator = closing
          if separator.kind.comma?
            @session.unsupported(separator.span, "multiple index arguments are outside the index-read slice")
          end
        end
        unless closing && closing.kind.right_bracket?
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected ']' after index expression")
        end
        @session.consume_item

        safe_suffix = @session.current_token
        safe = safe_suffix.try { |token| token.kind.question? && token.span.start_byte == closing.not_nil!.span.end_byte } == true
        if safe
          @session.consume_item
        end

        if assignment = @session.current_token
          if assignment.kind.assign?
            @session.unsupported(assignment.span, "index writes are outside the index-read slice")
          end
        end

        name = safe ? "[]?" : "[]"
        form = safe ? CallForm::IndexReadSafe : CallForm::IndexRead
        name_span = @session.source_span(opening.span.start_byte, opening.span.start_byte)
        @session.append(
          SyntaxNodeKind::Call,
          @session.source_span(receiver_span.start_byte, safe ? safe_suffix.not_nil!.span.end_byte : closing.not_nil!.span.end_byte),
          name: name,
          children: [receiver, index],
          call_form: form,
          name_span: name_span
        )
      end
    end

    private def advance_syntax_trivia : Nil
      count = 0
      while item = @session.raw_item_at(count)
        trivia = item.as?(ParseTrivia)
        break unless trivia && trivia.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment)
        count += 1
      end
      @session.advance_raw(count) if count > 0
    end
  end
end
