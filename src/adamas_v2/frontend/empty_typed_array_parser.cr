module AdamasV2
  # Owns adjacent empty array atoms. ExperimentalAdamas may leave the element
  # type contextual; `of Type` continues through the common recursive type
  # grammar and the existing typed-array source corridor.
  private class EmptyTypedArrayParser
    @session : ParseSession
    @typed_suffix : TypedArraySuffixParser
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession, types : TypeParser)
      @typed_suffix = TypedArraySuffixParser.new(@session, types)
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
          if marker = @session.current_token
            if marker.kind.keyword? && marker.value == "of"
              return @typed_suffix.parse(opening, closing, [] of NodeRef)
            end
          end

          unless @session.language_profile.experimental_adamas?
            @session.unsupported(
              @session.source_span(opening.span.start_byte, closing.span.end_byte),
              "bare empty arrays require the experimental Adamas source profile"
            )
          end

          @session.append(
            SyntaxNodeKind::ArrayLiteral,
            @session.source_span(opening.span.start_byte, closing.span.end_byte)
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
  end
end
