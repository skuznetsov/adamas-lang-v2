module AdamasV2
  # Parses the deliberately small, source-authenticated do-header form.
  # The scanner decision is entered before any header lookahead is demanded.
  private class BlockParameterParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse_after_do : Tuple(Array(BlockParameterMetadata), SourceSpan?)
      @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        parse_header
      end
    end

    def parse_after_brace : Tuple(Array(BlockParameterMetadata), SourceSpan?)
      @session.with_scan_decision(LexScanDecision::TypeSyntax) do
        parse_header
      end
    end

    private def parse_header : Tuple(Array(BlockParameterMetadata), SourceSpan?)
      @session.skip_horizontal_and_comments
      opening = @session.current_item
      opening_pipe = opening.as?(ParseToken)
      return {[] of BlockParameterMetadata, nil} unless opening_pipe && opening_pipe.kind.pipe?

      start_byte = opening_pipe.span.start_byte
      @session.consume_item
      parameters = [] of BlockParameterMetadata
      seen = Set(String).new

      loop do
        token = @session.current_item
        name_token = token.as?(ParseToken)
        unless name_token && name_token.kind.identifier?
          span = token.try(&.span) || @session.eof_span
          @session.unsupported(span, "call-block header requires a simple identifier parameter")
        end

        name = name_token.value
        unless valid_parameter_name?(name)
          @session.unsupported(name_token.span, "call-block parameter name is outside the simple identifier slice")
        end
        if seen.includes?(name)
          @session.unsupported(name_token.span, "duplicate call-block parameter name")
        end
        seen << name
        parameters << BlockParameterMetadata.new(name, name_token.span)
        @session.consume_item

        delimiter_item = @session.current_item
        delimiter = delimiter_item.as?(ParseToken)
        unless delimiter
          span = delimiter_item.try(&.span) || @session.eof_span
          @session.unsupported(span, "call-block parameter header must close on the same line")
        end
        if delimiter.kind.pipe?
          ending = delimiter.span
          @session.consume_item
          return {parameters, @session.source_span(start_byte, ending.end_byte)}
        elsif delimiter.kind.comma?
          @session.consume_item
          next
        else
          @session.unsupported(delimiter.span, "expected ',' or '|' in call-block parameter header")
        end
      end
    end

    private def valid_parameter_name?(name : String) : Bool
      return false if name == "_" || Lexer::KEYWORDS.includes?(name)
      return false if name.ends_with?('?') || name.ends_with?('!')

      SyntaxSourceLayout.new(@session.revision).valid_identifier_spelling?(name, allow_suffix: false)
    end
  end
end
