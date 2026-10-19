module AdamasV2
  # Owns the narrow `{ } of Key => Value` expression grammar. The lexer
  # decision is selected by ExpressionParser for this atom only; key/value
  # types share the common recursive grammar while source corridors stay here.
  private class EmptyTypedHashParser
    @session : ParseSession
    @types : TypeParser
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession, @types : TypeParser)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse(opening : ParseToken) : NodeRef
      unless opening.kind.left_brace?
        @session.reject(opening.span, ParseIssueCode::UnexpectedToken, "expected '{' before typed hash")
      end

      @session.with_nesting(opening.span, "empty typed hash") do
        @session.consume_item
        closing = current_marker("}") { |token| token.kind.right_brace? }
        require_horizontal_corridor!(opening.span.end_byte, closing.span.start_byte, "empty braces")
        @session.consume_item

        of_token = current_marker("of") do |token|
          token.kind.keyword? && token.value == "of"
        end
        require_horizontal_corridor!(closing.span.end_byte, of_token.span.start_byte, "closing brace and of")
        @session.consume_item

        key = @types.parse("typed hash key")
        key_span = @session.span_for(key)
        require_horizontal_corridor!(of_token.span.end_byte, key_span.start_byte, "of and key", require_separator: true)

        arrow = current_marker("=>") { |token| token.kind.fat_arrow? }
        require_horizontal_corridor!(key_span.end_byte, arrow.span.start_byte, "key and =>")
        @session.consume_item

        value = @types.parse("typed hash value")
        value_span = @session.span_for(value)
        require_horizontal_corridor!(arrow.span.end_byte, value_span.start_byte, "=> and value")

        @session.append(
          SyntaxNodeKind::HashLiteral,
          @session.source_span(opening.span.start_byte, value_span.end_byte),
          children: [key, value]
        )
      end
    end

    private def current_marker(description : String, &predicate : ParseToken -> Bool) : ParseToken
      item = @session.current_item
      if token = item.as?(ParseToken)
        return token if predicate.call(token)
        @session.unsupported(token.span, "expected #{description} in empty typed hash")
      end
      if item
        @session.unsupported(item.span, "expected #{description} in empty typed hash")
      end
      @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected #{description} in empty typed hash")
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
        "#{description} corridor is outside the empty typed hash slice"
      )
    end
  end
end
