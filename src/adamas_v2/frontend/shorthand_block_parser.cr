module AdamasV2
  # Parser-only proof for the one parenthesized receiver-argument slot that
  # may own a shorthand block. It is intentionally absent from the AST/wire.
  private struct ReceiverArgumentSlot
    getter receiver : NodeRef
    getter receiver_span : SourceSpan
    getter name : String
    getter name_span : SourceSpan
    getter opening_span : SourceSpan

    def initialize(
      @receiver : NodeRef,
      @receiver_span : SourceSpan,
      @name : String,
      @name_span : SourceSpan,
      @opening_span : SourceSpan,
    )
    end
  end

  private class ShorthandBlockParser
    @session : ParseSession
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def argument_slot(receiver : NodeRef, name : ParseToken, opening : ParseToken) : ReceiverArgumentSlot?
      return nil unless @session.receiver_shorthand_context_active?
      return nil unless opening.kind.left_paren? && name.kind.in?(LexTokenKind::Identifier, LexTokenKind::Keyword)

      receiver_span = @session.span_for(receiver)
      receiver_span.validate_for!(@session.revision)
      name.span.validate_for!(@session.revision)
      opening.span.validate_for!(@session.revision)
      return nil unless receiver_span.start_byte < receiver_span.end_byte &&
                        valid_receiver_name_layout?(receiver_span, name.span) &&
                        @layout.skip_syntax_trivia(name.span.end_byte, opening.span.start_byte) == opening.span.start_byte &&
                        @session.revision.byte_at(opening.span.start_byte) == '('.ord.to_u8

      ReceiverArgumentSlot.new(receiver, receiver_span, name.value, name.span, opening.span)
    end

    def adjacent_marker?(slot : ReceiverArgumentSlot, opening : ParseToken) : Bool
      amp = @session.current_token
      return false unless amp && valid_slot_prefix?(slot, opening.span, amp)
      dot = @session.raw_item_at(1).try(&.as?(ParseToken))
      return false unless dot && dot.kind.dot? && amp.span.end_byte == dot.span.start_byte
      return false unless @session.revision.byte_at(amp.span.start_byte) == '&'.ord.to_u8 &&
                          @session.revision.byte_at(dot.span.start_byte) == '.'.ord.to_u8
      @layout.skip_syntax_trivia(opening.span.end_byte, amp.span.start_byte) == amp.span.start_byte
    end

    def marker_at_argument_start? : Bool
      amp = @session.current_token
      return false unless amp && amp.kind.bitwise_and? && @session.revision.byte_at(amp.span.start_byte) == '&'.ord.to_u8
      dot = @session.raw_item_at(1).try(&.as?(ParseToken))
      return false unless dot
      dot.kind.dot? && amp.span.end_byte == dot.span.start_byte &&
        @session.revision.byte_at(dot.span.start_byte) == '.'.ord.to_u8
    end

    def parse(slot : ReceiverArgumentSlot, &parse_body : NodeRef -> NodeRef) : NodeRef
      amp = @session.current_token
      slot.opening_span.validate_for!(@session.revision)
      unless amp && valid_slot_prefix?(slot, slot.opening_span, amp) && marker_at_argument_start?
        @session.unsupported(@session.current_item.try(&.span) || @session.eof_span, "expected an adjacent '&.' receiver shorthand")
      end
      dot = @session.raw_item_at(1).try(&.as?(ParseToken))
      unless dot && dot.kind.dot? && amp.span.end_byte == dot.span.start_byte &&
             @session.revision.byte_at(dot.span.start_byte) == '.'.ord.to_u8
        @session.unsupported(amp.span, "receiver shorthand requires adjacent '&.' bytes")
      end

      @session.consume_item # Keep the authored dot for the ordinary postfix parser.
      receiver = @session.append(
        SyntaxNodeKind::ImplicitBlockReceiver,
        @session.source_span(dot.span.start_byte, dot.span.start_byte)
      )
      body = @session.with_receiver_shorthand_body do
        @session.with_receiver_shorthand_suppressed { yield receiver }
      end
      body_span = @session.span_for(body)
      @session.append(
        SyntaxNodeKind::ShorthandBlock,
        @session.source_span(amp.span.start_byte, body_span.end_byte),
        children: [body]
      )
    end

    private def valid_receiver_name_layout?(receiver_span : SourceSpan, name_span : SourceSpan) : Bool
      return false unless receiver_span.end_byte < name_span.start_byte

      dot = @layout.skip_syntax_trivia(receiver_span.end_byte, name_span.start_byte)
      return false unless dot && @session.revision.byte_at(dot) == '.'.ord.to_u8
      @layout.skip_syntax_trivia(dot + 1, name_span.start_byte) == name_span.start_byte
    end

    private def valid_slot_prefix?(slot : ReceiverArgumentSlot, opening_span : SourceSpan, amp : ParseToken) : Bool
      slot.receiver_span.validate_for!(@session.revision)
      slot.name_span.validate_for!(@session.revision)
      slot.opening_span.validate_for!(@session.revision)
      opening_span.validate_for!(@session.revision)
      amp.span.validate_for!(@session.revision)
      @session.receiver_shorthand_context_active? &&
        same_span?(slot.opening_span, opening_span) &&
        same_span?(slot.receiver_span, @session.span_for(slot.receiver)) &&
        valid_receiver_name_layout?(slot.receiver_span, slot.name_span) &&
        @layout.span_matches?(slot.name_span, slot.name) &&
        @session.revision.byte_at(opening_span.start_byte) == '('.ord.to_u8 &&
        @layout.skip_syntax_trivia(slot.name_span.end_byte, opening_span.start_byte) == opening_span.start_byte &&
        @layout.skip_syntax_trivia(opening_span.end_byte, amp.span.start_byte) == amp.span.start_byte
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end
  end
end
