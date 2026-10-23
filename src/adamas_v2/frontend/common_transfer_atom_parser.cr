module AdamasV2
  # Builds the source atom shared by Return, Break, and Next. The caller owns
  # any enclosing postfix control, so this parser only consumes the keyword
  # and its optional value.
  private class CommonTransferAtomParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse(
      keyword : ParseToken,
      context : StatementContext,
      stop_before_ternary_separator : Bool = false,
      &parse_payload : StatementContext -> NodeRef
    ) : NodeRef
      unless keyword.kind.keyword? && keyword.value.in?("return", "break", "next")
        @session.reject(keyword.span, ParseIssueCode::UnexpectedToken, "expected Return, Break, or Next")
      end

      actual = @session.current_token
      unless actual && actual.same_occurrence?(keyword)
        @session.reject(keyword.span, ParseIssueCode::UnexpectedToken, "transfer keyword is not at the current source position")
      end

      @session.consume_item

      value = if opening = adjacent_parenthesized_payload(keyword)
                parse_adjacent_parenthesized_payload(opening, context, &parse_payload)
              else
                has_horizontal_gap = @session.raw_item_at(0).as?(ParseTrivia).try(&.kind.horizontal_space?) == true
                @session.skip_horizontal_and_comments
                if has_horizontal_gap && payload_follows?(keyword, stop_before_ternary_separator)
                  if token = @session.current_token
                    if token.kind.star?
                      @session.unsupported(token.span, "splat control-transfer payloads are outside the current transfer syntax slice")
                    end
                  end
                  parse_payload.call(context)
                else
                  nil
                end
              end

      kind = case keyword.value
             when "return" then SyntaxNodeKind::Return
             when "break"  then SyntaxNodeKind::Break
             else               SyntaxNodeKind::Next
             end
      finish = value ? @session.span_for(value.not_nil!).end_byte : keyword.span.end_byte
      @session.append(
        kind,
        @session.source_span(keyword.span.start_byte, finish),
        children: value ? [value.not_nil!] : [] of NodeRef
      )
    end

    private def adjacent_parenthesized_payload(keyword : ParseToken) : ParseToken?
      opening = @session.peek_after_ignored(0).as?(ParseToken)
      return nil unless opening && opening.kind.left_paren?
      return nil unless opening.span.start_byte == keyword.span.end_byte

      opening
    end

    private def parse_adjacent_parenthesized_payload(
      opening : ParseToken,
      context : StatementContext,
      &parse_payload : StatementContext -> NodeRef
    ) : NodeRef?
      actual = @session.current_token
      unless actual && actual.same_occurrence?(opening)
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "transfer argument opener is not at the current source position")
      end
      @session.consume_item
      skip_parenthesized_layout

      # The close belongs to this atom's consumed extent, not the transfer's
      # Pin-compatible node span; parent expressions continue from after it.
      value = if closing = @session.current_token
                if closing.kind.right_paren?
                  nil
                else
                  if closing.kind.star?
                    @session.unsupported(closing.span, "splat control-transfer payloads are outside the current transfer syntax slice")
                  end
                  parse_payload.call(context)
                end
              else
                @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close transfer argument")
              end

      skip_parenthesized_layout
      if separator = @session.current_token
        if separator.kind.comma?
          @session.unsupported(separator.span, "tuple control-transfer payloads are outside the current transfer syntax slice")
        end
        unless separator.kind.right_paren?
          @session.reject(separator.span, ParseIssueCode::ExpectedRightParen, "expected ')' to close transfer argument")
        end
        @session.consume_item
      else
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close transfer argument")
      end
      value
    end

    private def payload_follows?(keyword : ParseToken, stop_before_ternary_separator : Bool) : Bool
      item = @session.current_item
      return false unless item
      return true if item.is_a?(ParseStringOpen)
      return false if item.is_a?(ParseTrivia) && item.kind.newline?

      token = item.as?(ParseToken)
      return false unless token
      return false if stop_before_ternary_separator && token.value == ":"
      return false if token.kind.in?(
                        LexTokenKind::Semicolon,
                        LexTokenKind::MacroControlClose,
                        LexTokenKind::MacroOutputClose,
                        LexTokenKind::RightParen,
                        LexTokenKind::RightBracket,
                        LexTokenKind::RightBrace,
                        LexTokenKind::Comma,
                        LexTokenKind::FatArrow,
                        LexTokenKind::Plus,
                        LexTokenKind::Minus,
                        LexTokenKind::PlusAssign,
                        LexTokenKind::MinusAssign,
                        LexTokenKind::StarAssign,
                        LexTokenKind::Dot,
                        LexTokenKind::InclusiveRangeDelimiter,
                        LexTokenKind::ExclusiveRangeDelimiter,
                      )
      return false if signed_integer_token?(token) && token.span.start_byte == keyword.span.end_byte
      return false if token.kind.keyword? && token.value.in?("if", "unless", "while", "until", "else", "elsif", "end", "when", "rescue", "ensure")

      true
    end

    private def signed_integer_token?(token : ParseToken) : Bool
      token.kind.integer_literal? && token.value.bytesize > 1 &&
        token.value.byte_at(0).in?(0x2b_u8, 0x2d_u8)
    end

    private def skip_parenthesized_layout : Nil
      loop do
        @session.skip_horizontal_and_comments
        trivia = @session.raw_item_at(0).as?(ParseTrivia)
        break unless trivia && trivia.kind.newline?
        @session.consume_item
      end
    end
  end
end
