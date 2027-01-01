module AdamasV2
  private struct NilPredicateMatch
    getter raw_count : Int32
    getter span : SourceSpan

    def initialize(@raw_count : Int32, @span : SourceSpan)
    end
  end

  # Recognizes only the receiver-owned nil? postfix. Lookahead buffers raw
  # events without demanding them; a match is committed through ParseSession.
  private class NilPredicateParser
    @session : ParseSession
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse_after(receiver : NodeRef, direct_numeric_receiver : Bool) : NodeRef?
      receiver_span = @session.span_for(receiver)
      matched = match_after(receiver_span)
      return nil unless matched

      if direct_numeric_receiver
        @session.unsupported(matched.span, "numeric receiver nil? predicate is outside the nominal method expression slice")
      end

      @session.advance_raw(matched.raw_count)
      @session.append(SyntaxNodeKind::NilPredicate, matched.span, children: [receiver])
    end

    private def match_after(receiver_span : SourceSpan) : NilPredicateMatch?
      dot_offset = skip_trivia(0)
      dot_item = @session.raw_item_at(dot_offset)
      dot = dot_item.try(&.as?(ParseToken))
      return nil unless dot && dot.kind.dot? &&
                        @layout.skip_complete_syntax_trivia(receiver_span.end_byte, dot.span.start_byte) == dot.span.start_byte

      keyword_offset = skip_trivia(dot_offset + 1)
      keyword_item = @session.raw_item_at(keyword_offset)
      keyword = keyword_item.try(&.as?(ParseToken))
      return nil unless keyword
      unless keyword.kind.keyword? && keyword.value == "nil?" &&
             @layout.skip_complete_syntax_trivia(dot.span.end_byte, keyword.span.start_byte) == keyword.span.start_byte &&
             @layout.keyword_span_matches?(keyword.span, "nil?")
        if @layout.nil_predicate_identifier_extension?(keyword.span)
          # `if a; a.nil?end` is valid, since a name ends at its '?'.
          if @session.raw_item_at(keyword_offset + 1).as?(ParseToken).try(&.kind.keyword?)
            @session.unsupported(keyword.span, "a keyword that touches the nil? predicate is outside the parser slice")
          end
          @session.reject(keyword.span, ParseIssueCode::UnexpectedToken, "invalid identifier continuation after nil? predicate")
        end
        return nil
      end

      raw_count = keyword_offset + 1
      finish_byte = keyword.span.end_byte

      if opening_item = @session.raw_item_at(raw_count)
        if opening = opening_item.as?(ParseToken)
          if opening.kind.left_paren? && opening.span.start_byte == keyword.span.end_byte
            closing_offset = skip_trivia(raw_count + 1)
            closing_item = @session.raw_item_at(closing_offset)
            if closing = closing_item.try(&.as?(ParseToken))
              if closing.kind.right_paren? &&
                 @layout.skip_complete_syntax_trivia(opening.span.end_byte, closing.span.start_byte) == closing.span.start_byte
                raw_count = closing_offset + 1
                finish_byte = closing.span.end_byte
              else
                @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "nil? parentheses must be empty")
              end
            else
              @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "nil? parentheses must be empty")
            end
          end
        end
      end

      separated_opening_offset = skip_trivia(raw_count)
      if separated_opening_offset > raw_count
        if separated_opening = @session.raw_item_at(separated_opening_offset).try(&.as?(ParseToken))
          if separated_opening.kind.left_paren?
            if @layout.skip_horizontal_only(finish_byte, separated_opening.span.start_byte) == separated_opening.span.start_byte
              @session.reject(separated_opening.span, ParseIssueCode::UnexpectedToken, "nil? empty parentheses must be adjacent")
            elsif separated_gap_has_newline_or_comment?(raw_count, separated_opening_offset) &&
                  separated_empty_parentheses_at?(separated_opening_offset)
              @session.unsupported(separated_opening.span, "separate parentheses after nil? are outside the expression slice")
            end
          end
        end
      end

      NilPredicateMatch.new(raw_count, @session.source_span(receiver_span.start_byte, finish_byte))
    end

    private def skip_trivia(offset : Int32) : Int32
      cursor = offset
      while item = @session.raw_item_at(cursor)
        trivia = item.as?(ParseTrivia)
        break unless trivia && trivia.kind.in?(TriviaKind::HorizontalSpace, TriviaKind::Newline, TriviaKind::Comment)
        cursor += 1
      end
      cursor
    end

    private def separated_gap_has_newline_or_comment?(start_offset : Int32, end_offset : Int32) : Bool
      cursor = start_offset
      while cursor < end_offset
        if trivia = @session.raw_item_at(cursor).try(&.as?(ParseTrivia))
          return true if trivia.kind.in?(TriviaKind::Newline, TriviaKind::Comment)
        end
        cursor += 1
      end
      false
    end

    private def separated_empty_parentheses_at?(opening_offset : Int32) : Bool
      opening = @session.raw_item_at(opening_offset).try(&.as?(ParseToken))
      return false unless opening && opening.kind.left_paren?

      closing_offset = skip_trivia(opening_offset + 1)
      closing = @session.raw_item_at(closing_offset).try(&.as?(ParseToken))
      return false unless closing
      closing.kind.right_paren? &&
        @layout.skip_complete_syntax_trivia(opening.span.end_byte, closing.span.start_byte) == closing.span.start_byte
    end
  end
end
