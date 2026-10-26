module AdamasV2
  # Parser-only proof for a call-argument slot that may own a shorthand block.
  # It is intentionally absent from the AST/wire.
  private struct ShorthandArgumentSlot
    getter receiver : NodeRef?
    getter receiver_span : SourceSpan?
    getter name : String
    getter name_span : SourceSpan
    getter opening_span : SourceSpan?

    def initialize(
      @receiver : NodeRef?,
      @receiver_span : SourceSpan?,
      @name : String,
      @name_span : SourceSpan,
      @opening_span : SourceSpan?,
    )
    end
  end

  private class ShorthandBlockParser
    @session : ParseSession
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def receiver_argument_slot(receiver : NodeRef, name : ParseToken, opening : ParseToken) : ShorthandArgumentSlot?
      return nil unless opening.kind.left_paren? && name.kind.in?(LexTokenKind::Identifier, LexTokenKind::Keyword)

      receiver_span = @session.span_for(receiver)
      receiver_span.validate_for!(@session.revision)
      name.span.validate_for!(@session.revision)
      opening.span.validate_for!(@session.revision)
      return nil unless valid_receiver_reference_layout?(receiver, receiver_span, name.span) &&
                        @layout.skip_syntax_trivia(name.span.end_byte, opening.span.start_byte) == opening.span.start_byte &&
                        @session.revision.byte_at(opening.span.start_byte) == '('.ord.to_u8

      ShorthandArgumentSlot.new(receiver, receiver_span, name.value, name.span, opening.span)
    end

    def direct_argument_slot(name : ParseToken, opening : ParseToken) : ShorthandArgumentSlot?
      return nil unless opening.kind.left_paren? && name.kind.in?(LexTokenKind::Identifier, LexTokenKind::Keyword)

      name.span.validate_for!(@session.revision)
      opening.span.validate_for!(@session.revision)
      return nil unless @layout.span_matches?(name.span, name.value) &&
                        @layout.skip_syntax_trivia(name.span.end_byte, opening.span.start_byte) == opening.span.start_byte &&
                        @session.revision.byte_at(opening.span.start_byte) == '('.ord.to_u8

      ShorthandArgumentSlot.new(nil, nil, name.value, name.span, opening.span)
    end

    def receiver_command_argument_slot(receiver : NodeRef, name : ParseToken) : ShorthandArgumentSlot?
      return nil unless name.kind.in?(LexTokenKind::Identifier, LexTokenKind::Keyword)

      receiver_span = @session.span_for(receiver)
      receiver_span.validate_for!(@session.revision)
      name.span.validate_for!(@session.revision)
      return nil unless valid_receiver_reference_layout?(receiver, receiver_span, name.span) &&
                        @layout.span_matches?(name.span, name.value)

      ShorthandArgumentSlot.new(receiver, receiver_span, name.value, name.span, nil)
    end

    def direct_command_argument_slot(name : ParseToken) : ShorthandArgumentSlot?
      return nil unless name.kind.in?(LexTokenKind::Identifier, LexTokenKind::Keyword)

      name.span.validate_for!(@session.revision)
      return nil unless @layout.span_matches?(name.span, name.value)

      ShorthandArgumentSlot.new(nil, nil, name.value, name.span, nil)
    end

    def marker_at_argument_start? : Bool
      amp = @session.current_token
      return false unless amp && amp.kind.bitwise_and? && @session.revision.byte_at(amp.span.start_byte) == '&'.ord.to_u8
      dot = @session.raw_item_at(1).try(&.as?(ParseToken))
      return false unless dot
      dot.kind.dot? && amp.span.end_byte == dot.span.start_byte &&
        @session.revision.byte_at(dot.span.start_byte) == '.'.ord.to_u8
    end

    def parse(
      slot : ShorthandArgumentSlot,
      prefix_arguments : Array(NodeRef),
      &parse_body : NodeRef -> NodeRef
    ) : NodeRef
      amp = @session.current_token
      unless amp && valid_slot_prefix?(slot, amp, prefix_arguments) && marker_at_argument_start?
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
        yield receiver
      end
      if explicit_block_span = explicit_block_opening_span(body)
        @session.unsupported(explicit_block_span, "explicit blocks inside receiver shorthand are outside the method expression slice")
      end
      body_span = @session.span_for(body)
      @session.append(
        SyntaxNodeKind::ShorthandBlock,
        @session.source_span(amp.span.start_byte, body_span.end_byte),
        children: [body]
      )
    end

    private def explicit_block_opening_span(root : NodeRef) : SourceSpan?
      pending = [root]
      until pending.empty?
        node = @session.node_for(pending.pop)
        if node.kind.call_with_block?
          if block = node.children[1]?
            return @session.span_for(block)
          end
        end
        node.children.each { |child| pending << child }
      end
      nil
    end

    private def valid_receiver_name_layout?(receiver_span : SourceSpan, name_span : SourceSpan) : Bool
      return false unless receiver_span.end_byte < name_span.start_byte

      dot = @layout.skip_syntax_trivia(receiver_span.end_byte, name_span.start_byte)
      return false unless dot && @session.revision.byte_at(dot) == '.'.ord.to_u8
      @layout.skip_syntax_trivia(dot + 1, name_span.start_byte) == name_span.start_byte
    end

    private def valid_receiver_reference_layout?(receiver : NodeRef, receiver_span : SourceSpan, name_span : SourceSpan) : Bool
      return valid_receiver_name_layout?(receiver_span, name_span) if receiver_span.start_byte < receiver_span.end_byte
      return false unless receiver_span.start_byte == receiver_span.end_byte

      node = @session.node_for(receiver)
      dot = receiver_span.start_byte
      return false unless node.kind.implicit_block_receiver? && dot > 0 && dot < @session.revision.byte_size
      return false unless @session.revision.byte_at(dot - 1) == '&'.ord.to_u8 &&
                          @session.revision.byte_at(dot) == '.'.ord.to_u8

      valid_receiver_name_layout?(receiver_span, name_span)
    end

    private def valid_slot_prefix?(
      slot : ShorthandArgumentSlot,
      amp : ParseToken,
      prefix_arguments : Array(NodeRef),
    ) : Bool
      slot.name_span.validate_for!(@session.revision)
      amp.span.validate_for!(@session.revision)

      receiver_layout = if receiver = slot.receiver
                          receiver_span = slot.receiver_span
                          return false unless receiver_span
                          receiver_span.validate_for!(@session.revision)
                          same_span?(receiver_span, @session.span_for(receiver)) &&
                            valid_receiver_reference_layout?(receiver, receiver_span, slot.name_span)
                        else
                          slot.receiver_span.nil?
                        end

      return false unless receiver_layout && @layout.span_matches?(slot.name_span, slot.name)

      if opening_span = slot.opening_span
        opening_span.validate_for!(@session.revision)
        @layout.skip_syntax_trivia(slot.name_span.end_byte, opening_span.start_byte) == opening_span.start_byte &&
          @session.revision.byte_at(opening_span.start_byte) == '('.ord.to_u8 &&
          valid_prefix_argument_layout?(opening_span.end_byte, amp.span.start_byte, prefix_arguments)
      else
        valid_command_prefix_argument_layout?(slot.name_span.end_byte, amp.span.start_byte, prefix_arguments)
      end
    end

    private def valid_command_prefix_argument_layout?(
      head_end : Int64,
      amp_start : Int64,
      prefix_arguments : Array(NodeRef),
    ) : Bool
      return false if head_end > amp_start

      if prefix_arguments.empty?
        return @layout.skip_horizontal_only(head_end, amp_start) == amp_start
      end

      first = @session.span_for(prefix_arguments.first)
      first.validate_for!(@session.revision)
      return false unless head_end < first.start_byte &&
                          @layout.skip_horizontal_only(head_end, first.start_byte) == first.start_byte

      prefix_arguments.each_with_index do |argument, index|
        argument_span = @session.span_for(argument)
        argument_span.validate_for!(@session.revision)
        node = @session.node_for(argument)
        consumed_end = @layout.expression_consumed_end(node) { |ref| @session.node_for(ref) }
        return false unless argument_span.start_byte < argument_span.end_byte && consumed_end &&
                            consumed_end >= argument_span.end_byte && consumed_end < amp_start

        next_start = if index + 1 < prefix_arguments.size
                       @session.span_for(prefix_arguments[index + 1]).start_byte
                     else
                       amp_start
                     end
        comma = @layout.skip_horizontal_only(consumed_end, next_start)
        return false unless comma && comma < next_start && @session.revision.byte_at(comma) == ','.ord.to_u8 &&
                            @layout.skip_complete_syntax_trivia(comma + 1, next_start) == next_start
      end
      true
    end

    private def valid_prefix_argument_layout?(
      opening_end : Int64,
      amp_start : Int64,
      prefix_arguments : Array(NodeRef),
    ) : Bool
      return false if opening_end > amp_start

      if prefix_arguments.empty?
        return @layout.skip_complete_syntax_trivia(opening_end, amp_start) == amp_start
      end

      cursor = opening_end
      index = 0
      while index < prefix_arguments.size
        argument = prefix_arguments[index]
        argument_span = @session.span_for(argument)
        argument_span.validate_for!(@session.revision)
        return false unless cursor <= argument_span.start_byte && argument_span.start_byte < argument_span.end_byte && argument_span.end_byte < amp_start
        return false unless @layout.skip_complete_syntax_trivia(cursor, argument_span.start_byte) == argument_span.start_byte

        comma = @layout.skip_complete_syntax_trivia(argument_span.end_byte, amp_start)
        return false unless comma && comma < amp_start && @session.revision.byte_at(comma) == ','.ord.to_u8
        cursor = comma + 1
        index += 1
      end

      @layout.skip_complete_syntax_trivia(cursor, amp_start) == amp_start
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end
  end
end
