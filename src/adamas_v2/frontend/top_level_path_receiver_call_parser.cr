module AdamasV2
  # Parses the narrow Constant.member(arguments) atom admitted for top-level
  # scalar expression statements. The callback deliberately owns argument
  # expressions so they keep the ordinary default-off parser policy.
  private class TopLevelPathReceiverCallParser
    @session : ParseSession
    @paths : PathParser

    def initialize(@session : ParseSession)
      @paths = PathParser.new(@session)
    end

    def parse(owner : ParseToken, &parse_scalar_argument : -> NodeRef) : NodeRef
      current = @session.current_token
      unless current && current.same_occurrence?(owner)
        @session.reject(owner.span, ParseIssueCode::UnexpectedToken, "expected a constant path receiver")
      end

      dot = @session.raw_item_at(1).as?(ParseToken)
      unless dot && dot.kind.dot? && dot.span.start_byte == owner.span.end_byte
        @session.unsupported(owner.span, "top-level receiver calls require one relative constant owner")
      end

      receiver = @paths.parse("expression receiver")
      receiver_span = @session.span_for(receiver)
      unless receiver_span.start_byte == owner.span.start_byte && receiver_span.end_byte == owner.span.end_byte
        @session.unsupported(owner.span, "top-level receiver calls require one relative constant owner")
      end
      dot = @session.current_token
      unless dot && dot.kind.dot?
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected '.' after constant receiver")
      end
      @session.consume_item
      @session.skip_horizontal_and_comments

      name = @session.current_token
      unless name
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a method name after '.'")
      end
      unless name.kind.identifier? && !name.value.ends_with?('?') && !name.value.ends_with?('!')
        @session.unsupported(name.span, "top-level receiver method name is outside the parser slice")
      end
      @session.consume_item
      @session.skip_horizontal_and_comments

      opening = @session.current_token
      unless opening && opening.kind.left_paren?
        item = @session.current_item
        @session.unsupported(item ? item.span : name.span, "top-level receiver calls require explicit parentheses")
      end
      @session.consume_item

      @session.with_nesting(opening.span, "call arguments") do
        arguments = parse_arguments { yield }
        closing = @session.current_token
        unless closing
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call")
        end
        unless closing.kind.right_paren?
          @session.reject(closing.span, ParseIssueCode::UnexpectedToken, "expected ')' to close call")
        end
        @session.consume_item
        @session.append(
          SyntaxNodeKind::Call,
          @session.source_span(receiver_span.start_byte, closing.span.end_byte),
          name: name.value,
          children: [receiver] + arguments,
          call_form: CallForm::ReceiverParenthesized,
          name_span: name.span
        )
      end
    end

    private def parse_arguments(&parse_scalar_argument : -> NodeRef) : Array(NodeRef)
      arguments = [] of NodeRef
      @session.skip_horizontal_and_comments
      if item = @session.current_item
        @session.unsupported(item.span, "multiline parenthesized calls are outside the parser slice") if item.is_a?(ParseTrivia) && item.kind.newline?
      end

      unless @session.current_token.try(&.kind.right_paren?)
        if @session.current_item.nil?
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call")
        end

        loop do
          arguments << yield
          @session.skip_horizontal_and_comments
          item = @session.current_item
          case item
          when ParseToken
            if item.kind.comma?
              @session.consume_item
              @session.skip_horizontal_and_comments
              if newline = @session.current_item.as?(ParseTrivia)
                @session.unsupported(newline.span, "multiline parenthesized calls are outside the parser slice") if newline.kind.newline?
              end
              if closing = @session.current_token
                @session.unsupported(closing.span, "trailing call comma is outside the parser slice") if closing.kind.right_paren?
              end
            elsif item.kind.right_paren?
              break
            else
              @session.unsupported(item.span, "top-level receiver call argument syntax is outside the parser slice")
            end
          when ParseTrivia
            @session.unsupported(item.span, "multiline parenthesized calls are outside the parser slice") if item.kind.newline?
            @session.unsupported(item.span, "top-level receiver call argument syntax is outside the parser slice")
          when nil
            @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close call")
          else
            @session.unsupported(item.span, "top-level receiver call argument syntax is outside the parser slice")
          end

          break if @session.current_token.try(&.kind.right_paren?)
        end
      end
      arguments
    end
  end
end
