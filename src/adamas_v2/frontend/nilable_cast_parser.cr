module AdamasV2
  private struct NilableCastTriviaRun
    getter end_byte : Int64
    getter event_count : Int32
    getter has_newline_or_comment : Bool

    def initialize(@end_byte : Int64, @event_count : Int32, @has_newline_or_comment : Bool)
    end
  end

  # Recognizes the measured receiver-owned `.as? (Type)` postfix. Lookahead
  # reads private raw events only; ParseSession demand commits a recognized
  # suffix before TypeParser enters TypeSyntax for its target.
  private class NilableCastParser
    @session : ParseSession
    @types : TypeParser
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession, @types : TypeParser)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse_after(receiver : NodeRef) : NodeRef?
      receiver_span = @session.span_for(receiver)
      dot_offset = skip_trivia(0)
      dot_item = @session.raw_item_at(dot_offset)
      dot = dot_item.try(&.as?(ParseToken))
      return nil unless dot && dot.kind.dot? &&
                        @layout.skip_complete_syntax_trivia(receiver_span.end_byte, dot.span.start_byte) == dot.span.start_byte

      keyword_offset = skip_trivia(dot_offset + 1)
      keyword = @session.raw_item_at(keyword_offset).try(&.as?(ParseToken))
      return nil unless keyword &&
                        @layout.skip_complete_syntax_trivia(dot.span.end_byte, keyword.span.start_byte) == keyword.span.start_byte

      if keyword.kind.keyword? && keyword.value == "as" && @layout.keyword_span_matches?(keyword.span, "as")
        return guard_ordinary_as(keyword_offset, keyword)
      end

      return nil unless keyword.kind.keyword? && keyword.value == "as?" &&
                        @layout.keyword_span_matches?(keyword.span, "as?")

      parse_nilable_cast(receiver, receiver_span, keyword_offset, keyword)
    end

    private def guard_ordinary_as(keyword_offset : Int32, keyword : ParseToken) : NodeRef?
      after_keyword = keyword_offset + 1
      trivia = source_trivia_run(keyword.span.end_byte)
      return nil unless trivia && !trivia.has_newline_or_comment &&
                        trivia.end_byte < @session.revision.byte_size &&
                        @session.revision.byte_at(trivia.end_byte) == '('.ord.to_u8
      opening_offset = after_keyword + trivia.event_count
      opening = @session.raw_item_at(opening_offset).try(&.as?(ParseToken))
      return nil unless opening && opening.kind.left_paren? && opening.span.start_byte == trivia.end_byte

      # Deliberately do not demand or parse the ordinary cast target.
      @session.advance_raw(after_keyword)
      @session.unsupported(keyword.span, "ordinary as casts are outside the nilable-cast expression slice")
    end

    private def parse_nilable_cast(
      receiver : NodeRef,
      receiver_span : SourceSpan,
      keyword_offset : Int32,
      keyword : ParseToken,
    ) : NodeRef
      after_keyword = keyword_offset + 1

      trivia = source_trivia_run(keyword.span.end_byte)
      if trivia && !trivia.has_newline_or_comment && trivia.end_byte < @session.revision.byte_size &&
         @session.revision.byte_at(trivia.end_byte) == '('.ord.to_u8
        opening_offset = after_keyword + trivia.event_count
        opening = @session.raw_item_at(opening_offset).try(&.as?(ParseToken))
        if opening && opening.kind.left_paren? && opening.span.start_byte == trivia.end_byte
          return parse_parenthesized(receiver, receiver_span, opening_offset)
        end
      end

      # A line break or complete comment before `(` is the pin's malformed
      # separator, not a cast argument list. Demand it in source order before
      # reporting the rejection so lexical priority remains unchanged.
      if trivia && trivia.has_newline_or_comment && trivia.end_byte < @session.revision.byte_size &&
         @session.revision.byte_at(trivia.end_byte) == '('.ord.to_u8
        trivia_opening_offset = after_keyword + trivia.event_count
        trivia_opening = @session.raw_item_at(trivia_opening_offset).try(&.as?(ParseToken))
        if trivia_opening && trivia_opening.kind.left_paren? && trivia_opening.span.start_byte == trivia.end_byte
          @session.advance_raw(trivia_opening_offset + 1)
          @session.reject(trivia_opening.span, ParseIssueCode::UnexpectedToken, "newline or comment before '(' is not admitted after as?")
        end
      end

      # Pin-valid bare targets remain unimplemented. Do not demand the first
      # target event until TypeParser has selected TypeSyntax.
      @session.advance_raw(after_keyword)
      target = parse_type_target
      @session.unsupported(@session.span_for(target), "bare nilable cast targets are outside the parenthesized slice")
    end

    private def parse_parenthesized(
      receiver : NodeRef,
      receiver_span : SourceSpan,
      opening_offset : Int32,
    ) : NodeRef
      @session.advance_raw(opening_offset + 1)
      target = parse_type_target

      advance_syntax_trivia
      closing = @session.current_token
      unless closing && closing.kind.right_paren?
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' after nilable cast target")
      end
      @session.consume_item

      unless path_through_nilable_target?(target)
        @session.unsupported(@session.span_for(target), "nilable cast targets require a Path optionally wrapped in NilableType")
      end

      @session.append(
        SyntaxNodeKind::NilableCast,
        @session.source_span(receiver_span.start_byte, closing.span.end_byte),
        children: [receiver, target]
      )
    end

    private def path_through_nilable_target?(target : NodeRef) : Bool
      node = @session.node_for(target)
      loop do
        return true if node.kind.path?
        return false unless node.kind.nilable_type? && node.children.size == 1
        node = @session.node_for(node.children.first)
      end
    end

    private def parse_type_target : NodeRef
      # TypeParser owns all target-token demand. This surrounding scope lets
      # the cast helper consume measured newlines/comments before the type
      # root without first scanning them under the legacy expression policy.
      @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        advance_syntax_trivia
        @types.parse("nilable cast target")
      end
    end

    private def advance_syntax_trivia : Nil
      count = skip_trivia(0)
      @session.advance_raw(count) if count > 0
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

    private def source_trivia_run(start_byte : Int64) : NilableCastTriviaRun?
      cursor = start_byte
      events = 0
      newline_or_comment = false
      source = @session.revision

      while cursor < source.byte_size
        byte = source.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8
          events += 1
          while cursor < source.byte_size && source.byte_at(cursor).in?(0x20_u8, 0x09_u8)
            cursor += 1
          end
        when 0x0a_u8
          cursor += 1
          events += 1
          newline_or_comment = true
        when 0x0d_u8
          return nil if cursor + 1 >= source.byte_size || source.byte_at(cursor + 1) != 0x0a_u8
          cursor += 2
          events += 1
          newline_or_comment = true
        when '#'.ord.to_u8
          comment_start = cursor
          cursor += 1
          while cursor < source.byte_size && source.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
          return nil if cursor == source.byte_size
          return nil if (comment_start...cursor).any? { |offset| source.byte_at(offset) == 0_u8 }
          events += 1
          newline_or_comment = true
        else
          break
        end
      end

      NilableCastTriviaRun.new(cursor, events, newline_or_comment)
    end
  end
end
