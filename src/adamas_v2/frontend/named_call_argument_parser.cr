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
      return false unless key && key.kind.identifier?

      # Expression parsing keeps ternary delimiters active around its
      # operands. In that context the scanner has already admitted a single
      # colon as a ParseToken; in the legacy context the same source byte can
      # remain an unsupported hint until TypeColon is selected below.
      colon_candidate = @session.peek_after_ignored(1)
      colon_start = case colon_candidate
                    when ParseUnsupported
                      colon_candidate.span.start_byte
                    when ParseToken
                      return false unless colon_candidate.kind.colon?
                      colon_candidate.span.start_byte
                    else
                      return false
                    end

      return false if colon_start >= @session.revision.byte_size
      return false unless @session.revision.byte_at(colon_start) == ':'.ord.to_u8
      return false if colon_start + 1 < @session.revision.byte_size &&
                      @session.revision.byte_at(colon_start + 1) == ':'.ord.to_u8

      true
    end

    def parse(&parse_value : -> NodeRef) : NodeRef
      key = @session.current_token
      unless key && key.kind.identifier? && named_argument_ahead?
        item = @session.current_item
        @session.unsupported(item ? item.span : @session.eof_span, "expected an identifier-key named argument")
      end
      @session.unsupported(key.span, "named call arguments in receiver-qualified method bodies are outside the parser slice") if @session.receiver_method_named_arguments_forbidden?
      if @names.includes?(key.value)
        @session.unsupported(key.span, "duplicate named call argument '#{key.value}'")
      end

      @session.with_scan_decision(LexScanDecision::TypeColon) do
        rescanned_key = @session.current_token
        unless rescanned_key && rescanned_key.kind.identifier? && rescanned_key.span.start_byte == key.span.start_byte &&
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
  end
end
