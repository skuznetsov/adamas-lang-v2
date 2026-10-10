module AdamasV2
  # Parsed bracket syntax shared by read and write publication. This value is
  # deliberately not a syntax node: callers decide the operation before they
  # append anything to the public arena.
  private struct ParsedIndexAccess
    getter receiver : NodeRef
    getter index : NodeRef
    getter opening_span : SourceSpan
    getter closing_span : SourceSpan
    getter safe_suffix_span : SourceSpan?
    getter span : SourceSpan

    def initialize(
      @receiver : NodeRef,
      @index : NodeRef,
      @opening_span : SourceSpan,
      @closing_span : SourceSpan,
      @safe_suffix_span : SourceSpan?,
      @span : SourceSpan,
    )
    end

    def safe? : Bool
      !@safe_suffix_span.nil?
    end

    def name : String
      safe? ? "[]?" : "[]"
    end

    def name_span(revision : SourceRevision) : SourceSpan
      SourceSpan.new(revision, @opening_span.start_byte, @opening_span.start_byte)
    end
  end

  # Consumes one receiver[index] or receiver[index]? access without publishing
  # an operation node. The caller selects read versus write only after this
  # complete, source-owned bracket result is available.
  private class IndexAccessParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse_after(
      receiver : NodeRef,
      yield_before_floor_division : Bool = false,
      &parse_index : -> NodeRef
    ) : ParsedIndexAccess?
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
        if @session.empty_typed_hash_expression?(index)
          @session.unsupported(@session.span_for(index), "empty typed hash cannot be an index expression")
        end
        if @session.empty_typed_array_expression?(index)
          @session.unsupported(@session.span_for(index), "empty typed array cannot be an index expression")
        end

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

        yield_to_floor_division = yield_before_floor_division &&
                                  @session.floor_division_candidate_after?(closing.not_nil!.span.end_byte)
        suffix = yield_to_floor_division ? nil : @session.current_token
        safe = suffix.try { |token| token.kind.question? && token.span.start_byte == closing.not_nil!.span.end_byte } == true
        safe_suffix_span = if safe
                             @session.consume_item.as(ParseToken).span
                           else
                             nil
                           end
        finish = safe_suffix_span.try(&.end_byte) || closing.not_nil!.span.end_byte
        access_span = @session.source_span(receiver_span.start_byte, finish)

        ParsedIndexAccess.new(
          receiver,
          index,
          opening.span,
          closing.not_nil!.span,
          safe_suffix_span,
          access_span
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
