require "set"

module AdamasV2
  # Parses one parenthesized direct/receiver call's named argument section.
  # The caller continues to own expression parsing and argument boundaries.
  private class NamedCallArgumentParser
    @session : ParseSession
    @names : Set(String)
    @saw_named_arguments : Bool
    @last_argument_named : Bool

    def initialize(@session : ParseSession)
      @names = Set(String).new
      @saw_named_arguments = false
      @last_argument_named = false
    end

    def saw_named_arguments? : Bool
      @saw_named_arguments
    end

    def last_argument_named? : Bool
      @last_argument_named
    end

    def named_argument_ahead? : Bool
      key = @session.current_token
      return false unless key && named_key_token?(key)

      # Crystal recognizes a named key only when its colon starts immediately
      # after the identifier. Select TypeColon later, after this source check.
      colon_start = key.span.end_byte
      return false if colon_start >= @session.revision.byte_size
      return false unless @session.revision.byte_at(colon_start) == ':'.ord.to_u8
      return false if colon_start + 1 < @session.revision.byte_size &&
                      @session.revision.byte_at(colon_start + 1) == ':'.ord.to_u8

      true
    end

    def parse(&parse_value : -> NodeRef) : NodeRef
      key = @session.current_token
      unless key && named_key_token?(key) && named_argument_ahead?
        item = @session.current_item
        @session.unsupported(item ? item.span : @session.eof_span, "expected a named argument key")
      end
      if @names.includes?(key.value)
        @session.unsupported(key.span, "duplicate named call argument '#{key.value}'")
      end

      @session.with_scan_decision(LexScanDecision::TypeColon) do
        rescanned_key = @session.current_token
        unless rescanned_key && named_key_token?(rescanned_key) && rescanned_key.span.start_byte == key.span.start_byte &&
               rescanned_key.span.end_byte == key.span.end_byte && rescanned_key.value == key.value
          @session.unsupported(key.span, "named argument key changed while selecting its colon")
        end
        @session.consume_item
        @session.skip_horizontal_and_comments
        colon_token = @session.current_token
        unless colon_token && colon_token.kind.colon? &&
               colon_token.span.start_byte < @session.revision.byte_size &&
               @session.revision.byte_at(colon_token.span.start_byte) == ':'.ord.to_u8 &&
               (colon_token.span.start_byte + 1 >= @session.revision.byte_size ||
               @session.revision.byte_at(colon_token.span.start_byte + 1) != ':'.ord.to_u8)
          hint = @session.peek_after_ignored(0)
          @session.unsupported(hint ? hint.span : key.span, "named argument requires one ':' after its identifier")
        end
        @session.consume_item
      end

      # Keep the TypeColon scan decision scoped to the key and separator.
      # Value parsing runs after with_scan_decision has restored the caller's
      # normal lazy scan context.
      @names << key.value
      @saw_named_arguments = true
      skip_named_value_layout
      value = yield
      value_span = @session.span_for(value)
      @last_argument_named = true
      @session.append(
        SyntaxNodeKind::NamedArgument,
        @session.source_span(key.span.start_byte, value_span.end_byte),
        name: key.value,
        children: [value],
        name_span: key.span
      )
    end

    def record_positional_argument! : Nil
      @last_argument_named = false
    end

    # A newline is admitted after a named separator only. Positional argument
    # layout continues to be governed by ExpressionParser's existing boundary.
    private def skip_named_value_layout : Nil
      loop do
        @session.skip_horizontal_and_comments
        item = @session.current_item
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.consume_item
      end
      @session.skip_horizontal_and_comments
    end

    private def named_key_token?(token : ParseToken) : Bool
      token.kind.identifier? ||
        (token.kind.keyword? && token.value.in?("break", "next", "return") && @session.keyword_colon_space_follows?(token))
    end
  end
end
