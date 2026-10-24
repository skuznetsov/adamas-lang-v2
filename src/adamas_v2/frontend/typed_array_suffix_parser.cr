module AdamasV2
  # Adds the recursive type suffix to a parsed bracketed element list.
  # Element parsing and the typed suffix remain separate productions so the
  # existing untyped array node kind and grammar are unchanged.
  private class TypedArraySuffixParser
    @session : ParseSession
    @types : TypeParser
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession, @types : TypeParser)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse(opening : ParseToken, closing : ParseToken, elements : Array(NodeRef)) : NodeRef
      marker = current_of_marker
      require_horizontal_corridor!(closing.span.end_byte, marker.span.start_byte, "closing bracket and of")
      @session.consume_item

      type = @types.parse_expression_owned_type("typed array element")
      type_span = @session.span_for(type)
      require_horizontal_corridor!(marker.span.end_byte, type_span.start_byte, "of and element type", require_separator: true)

      children = elements.dup
      children << type
      @session.append(
        SyntaxNodeKind::ArrayLiteral,
        @session.source_span(opening.span.start_byte, type_span.end_byte),
        children: children
      )
    end

    private def current_of_marker : ParseToken
      item = @session.current_item
      if token = item.as?(ParseToken)
        return token if token.kind.keyword? && token.value == "of"
        @session.unsupported(token.span, "expected 'of' after typed array elements")
      end
      if item
        @session.unsupported(item.span, "expected 'of' after typed array elements")
      end
      @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'of' after typed array elements")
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
        "#{description} corridor is outside the typed array slice"
      )
    end
  end
end
