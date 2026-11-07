module AdamasV2
  # Parses the single-star marker used in Call argument slots. The marker is
  # kept in a wrapper node so later consumers cannot mistake the operand for
  # one ordinary scalar argument.
  private class CallArgumentSplatParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def marker_at_argument_start? : Bool
      marker = @session.current_token
      !!(marker && marker.kind.star? && @session.revision.byte_at(marker.span.start_byte) == '*'.ord.to_u8)
    end

    # In command-call position the callee is followed by horizontal trivia,
    # then an adjacent `*operand`. A spaced `* operand` remains multiplication.
    def command_argument_ahead?(horizontal_gap : ParseTrivia) : Bool
      marker = @session.raw_item_at(2).as?(ParseToken)
      return false unless marker && marker.kind.star? && marker.span.start_byte == horizontal_gap.span.end_byte &&
                          @session.revision.byte_at(marker.span.start_byte) == '*'.ord.to_u8

      operand = @session.raw_item_at(3)
      !!(operand && !operand.is_a?(ParseTrivia) && operand.span.start_byte == marker.span.end_byte)
    end

    def parse(&parse_operand : -> NodeRef) : NodeRef
      marker = @session.current_token
      unless marker && marker.kind.star? && @session.revision.byte_at(marker.span.start_byte) == '*'.ord.to_u8
        @session.reject(@session.current_item.try(&.span) || @session.eof_span,
          ParseIssueCode::ExpectedExpression, "expected a call argument splat marker")
      end

      marker_span = marker.not_nil!.span
      following = @session.raw_item_at(1)
      if second_star = following.as?(ParseToken)
        if second_star.kind.star? && second_star.span.start_byte == marker_span.end_byte
          @session.unsupported(
            @session.source_span(marker_span.start_byte, second_star.span.end_byte),
            "double-splat call arguments are outside the parser slice"
          )
        end
      end
      unless following && !following.is_a?(ParseTrivia) && following.span.start_byte == marker_span.end_byte
        @session.reject(marker_span, ParseIssueCode::ExpectedExpression,
          "call argument splat operand must immediately follow '*'")
      end

      @session.consume_item
      operand = yield
      operand_span = @session.span_for(operand)
      unless operand_span.start_byte == marker_span.end_byte && marker_span.start_byte < operand_span.end_byte
        @session.reject(marker_span, ParseIssueCode::ExpectedExpression,
          "call argument splat requires one adjacent expression operand")
      end

      @session.append(
        SyntaxNodeKind::CallArgumentSplat,
        @session.source_span(marker_span.start_byte, operand_span.end_byte),
        children: [operand]
      )
    end
  end
end
