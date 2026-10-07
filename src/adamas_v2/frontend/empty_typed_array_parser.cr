module AdamasV2
  # Owns the measured `[] of Type` atom. The scanner decision is selected by
  # ParseSession only when an otherwise unsupported `[` begins an expression;
  # this parser admits adjacent brackets, horizontal marker spacing, and one
  # relative constant path.
  private class EmptyTypedArrayParser
    @session : ParseSession
    @paths : PathParser
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession, @paths : PathParser)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse(opening : ParseToken) : NodeRef
      unless opening.kind.left_bracket?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected '[' before typed array")
      end

      @session.with_scan_decision(LexScanDecision::EmptyTypedArray) do
        @session.with_nesting(opening.span, "empty typed array") do
          @session.consume_item
          closing = current_marker("]") { |token| token.kind.right_bracket? }
          unless closing.span.start_byte == opening.span.end_byte
            @session.unsupported(@session.source_span(opening.span.start_byte, closing.span.end_byte), "empty typed array brackets must be adjacent")
          end
          @session.consume_item

          of_token = current_marker("of") do |token|
            token.kind.keyword? && token.value == "of"
          end
          require_horizontal_corridor!(closing.span.end_byte, of_token.span.start_byte, "closing bracket and of")
          @session.consume_item

          type_path = @paths.parse("typed array element")
          type_span = @session.span_for(type_path)
          unless @session.simple_relative_path?(type_path)
            @session.unsupported(type_span, "typed array element must be one relative constant path segment")
          end
          require_horizontal_corridor!(of_token.span.end_byte, type_span.start_byte, "of and element type", require_separator: true)

          @session.append(
            SyntaxNodeKind::ArrayLiteral,
            @session.source_span(opening.span.start_byte, type_span.end_byte),
            children: [type_path]
          )
        end
      end
    end

    private def current_marker(description : String, &predicate : ParseToken -> Bool) : ParseToken
      item = @session.current_item
      if token = item.as?(ParseToken)
        return token if predicate.call(token)
        @session.unsupported(token.span, "expected #{description} in empty typed array")
      end
      if item
        @session.unsupported(item.span, "expected #{description} in empty typed array")
      end
      @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected #{description} in empty typed array")
    end

    private def require_horizontal_corridor!(
      start_byte : Int64,
      finish_byte : Int64,
      description : String,
      require_separator : Bool = false,
    ) : Nil
      cursor = @layout.skip_horizontal_only(start_byte, finish_byte)
      valid = cursor == finish_byte && (!require_separator || finish_byte > start_byte)
      return if valid

      @session.unsupported(
        @session.source_span(start_byte, finish_byte),
        "#{description} corridor is outside the empty typed array slice"
      )
    end
  end
end
