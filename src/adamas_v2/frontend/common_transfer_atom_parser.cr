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
                if has_horizontal_gap && (payload = payload_follows?(keyword, context, stop_before_ternary_separator))
                  if token = payload.as?(ParseToken)
                    refuse_unread_payload_form!(token)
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

    private def refuse_unread_payload_form!(token : ParseToken) : Nil
      if token.kind.star?
        @session.unsupported(token.span, "splat control-transfer payloads are outside the current transfer syntax slice")
      end
      if NamedCallArgumentParser.new(@session).named_argument_ahead?
        @session.unsupported(token.span, "named control-transfer payloads are outside the current transfer syntax slice")
      end
      if OutArgumentParser.new(@session).marker_at_argument_start?
        @session.unsupported(token.span, "an out argument or a call named out as a control-transfer payload is outside the current transfer syntax slice")
      end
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
      value = if item = @session.expression_start_item(context)
                if token = item.as?(ParseToken)
                  if token.kind.right_paren?
                    nil
                  else
                    refuse_unread_payload_form!(token)
                    parse_payload.call(context)
                  end
                else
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

    private def payload_follows?(keyword : ParseToken, context : StatementContext, stop_before_ternary_separator : Bool) : ParseEvent?
      item = @session.expression_start_item(context)
      return nil unless item
      return item if item.is_a?(ParseStringOpen) || item.is_a?(ParseRegexOpen)
      return nil if item.is_a?(ParseTrivia) && item.kind.newline?

      token = item.as?(ParseToken)
      return nil unless token
      return nil if stop_before_ternary_separator && token.value == ":"
      return nil if token.kind.compound_assignment?
      return signed_operand_follows?(token) ? item : nil if token.kind.in?(LexTokenKind::Plus, LexTokenKind::Minus)
      return nil if token.kind.in?(
                      LexTokenKind::Semicolon,
                      LexTokenKind::MacroControlClose,
                      LexTokenKind::MacroOutputClose,
                      LexTokenKind::RightParen,
                      LexTokenKind::RightBracket,
                      LexTokenKind::RightBrace,
                      LexTokenKind::Comma,
                      LexTokenKind::FatArrow,
                      LexTokenKind::WrappingPlus,
                      LexTokenKind::WrappingMinus,
                      LexTokenKind::WrappingStar,
                      LexTokenKind::Dot,
                      LexTokenKind::InclusiveRangeDelimiter,
                      LexTokenKind::ExclusiveRangeDelimiter,
                    )
      return nil if signed_numeric_token?(token) && token.span.start_byte == keyword.span.end_byte
      return nil if token.kind.keyword? && token.value.in?("if", "unless", "while", "until", "else", "elsif", "end", "when", "rescue", "ensure")

      item
    end

    # `return -x` negates the operand. With a space after the sign, `return - x`
    # subtracts from the transfer itself, which Crystal refuses.
    private def signed_operand_follows?(sign : ParseToken) : Bool
      return false if sign.span.end_byte >= @session.revision.byte_size
      !@session.revision.byte_at(sign.span.end_byte).unsafe_chr.ascii_whitespace?
    end

    private def signed_numeric_token?(token : ParseToken) : Bool
      token.kind.in?(LexTokenKind::IntegerLiteral, LexTokenKind::FloatLiteral) && token.value.bytesize > 1 &&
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
