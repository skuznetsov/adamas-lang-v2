module AdamasV2
  # Parses the shared simple-name header for brace and do/end blocks. The
  # scanner decision is entered before any header lookahead is demanded.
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
      opening_pipe_offset = horizontal_opening_pipe_offset
      return {[] of BlockParameterMetadata, nil} unless opening_pipe_offset

      @session.advance_raw(opening_pipe_offset)
      opening_pipe = header_item_token("call-block header requires its opening pipe")
      unless opening_pipe.kind.pipe?
        @session.unsupported(opening_pipe.span, "call-block header requires its opening pipe")
      end

      start_byte = opening_pipe.span.start_byte
      @session.advance_raw(1)
      parameters = [] of BlockParameterMetadata
      seen = Set(String).new
      after_comma = false

      while true
        skip_header_spacing
        while comment = @session.raw_item_at(0).as?(ParseTrivia)
          break unless comment.kind.comment?
          unless after_comma
            @session.unsupported(comment.span, "call-block header comments are only admitted after a comma")
          end
          @session.advance_raw(1)
          newline = @session.raw_item_at(0).as?(ParseTrivia)
          unless newline && newline.kind.newline?
            @session.unsupported(comment.span, "call-block header comment must be followed by a newline")
          end
          @session.advance_raw(1)
          skip_header_spacing
        end

        item = @session.raw_item_at(0)
        token = item.as?(ParseToken)
        if token && token.kind.pipe? && after_comma && !parameters.empty?
          ending = token.span
          @session.advance_raw(1)
          return {parameters, @session.source_span(start_byte, ending.end_byte)}
        end
        parameter = parse_parameter(seen)
        parameters << parameter
        after_comma = false

        skip_header_spacing
        delimiter_item = @session.raw_item_at(0)
        delimiter = delimiter_item.as?(ParseToken)
        unless delimiter
          span = delimiter_item.try(&.span) || @session.eof_span
          @session.unsupported(span, "call-block header requires a comma or closing pipe")
        end
        if delimiter.kind.pipe?
          ending = delimiter.span
          @session.advance_raw(1)
          return {parameters, @session.source_span(start_byte, ending.end_byte)}
        elsif delimiter.kind.comma?
          @session.advance_raw(1)
          after_comma = true
        else
          @session.unsupported(delimiter.span, "expected ',' or '|' in call-block parameter header")
        end
      end
    end

    private def parse_parameter(seen : Set(String)) : BlockParameterMetadata
      item = @session.raw_item_at(0)
      token = item.as?(ParseToken)
      if token && token.kind.left_paren?
        return parse_tuple_parameter(token, seen)
      end

      unless token && (token.kind.underscore? || ContextualNameGrammar.simple_local_block_parameter_token?(token.kind, token.value))
        @session.unsupported(item.try(&.span) || @session.eof_span, "call-block header requires a simple identifier or parenthesized tuple parameter")
      end

      name = token.value
      unless valid_parameter_name?(name)
        @session.unsupported(token.span, "call-block parameter name is outside the simple identifier slice")
      end
      parameter = BlockParameterMetadata.new(name, token.span)
      unless parameter.discard?
        if seen.includes?(name)
          @session.unsupported(token.span, "duplicate call-block parameter name")
        end
        seen << name
      end
      @session.advance_raw(1)
      parameter
    end

    private def parse_tuple_parameter(opening : ParseToken, seen : Set(String)) : BlockParameterMetadata
      @session.with_nesting(opening.span, "call-block tuple parameter") do
        @session.advance_raw(1)
        children = [] of BlockParameterMetadata
        skip_tuple_prefix_spacing

        first = @session.raw_item_at(0)
        first_token = first.as?(ParseToken)
        if first_token && first_token.kind.right_paren?
          @session.unsupported(first_token.span, "empty call-block tuple parameters are outside the admitted grammar")
        end

        loop do
          children << parse_parameter(seen)
          skip_header_spacing
          delimiter_item = @session.raw_item_at(0)
          delimiter = delimiter_item.as?(ParseToken)
          unless delimiter
            @session.unsupported(delimiter_item.try(&.span) || @session.eof_span, "call-block tuple parameter requires ',' or ')'")
          end

          if delimiter.kind.right_paren?
            @session.advance_raw(1)
            return BlockParameterMetadata.tuple(
              @session.source_span(opening.span.start_byte, delimiter.span.end_byte),
              children
            )
          elsif delimiter.kind.comma?
            @session.advance_raw(1)
            skip_tuple_prefix_spacing
            next_item = @session.raw_item_at(0)
            next_token = next_item.as?(ParseToken)
            if next_token && next_token.kind.right_paren?
              @session.advance_raw(1)
              return BlockParameterMetadata.tuple(
                @session.source_span(opening.span.start_byte, next_token.span.end_byte),
                children
              )
            end
          else
            @session.unsupported(delimiter.span, "expected ',' or ')' in call-block tuple parameter")
          end
        end
      end
    end

    # Pin admits line comments/newlines after a tuple opener and comma. Keep
    # comments out of the parameter token itself and require their terminating
    # newline before looking for the next recursive element.
    private def skip_tuple_prefix_spacing : Nil
      loop do
        skip_header_spacing
        comment = @session.raw_item_at(0).as?(ParseTrivia)
        break unless comment && comment.kind.comment?
        @session.advance_raw(1)
        newline = @session.raw_item_at(0).as?(ParseTrivia)
        unless newline && newline.kind.newline?
          @session.unsupported(comment.span, "call-block tuple comment must be followed by a newline")
        end
        @session.advance_raw(1)
      end
    end

    private def horizontal_opening_pipe_offset : Int32?
      offset = 0
      while item = @session.raw_item_at(offset)
        if trivia = item.as?(ParseTrivia)
          if trivia.kind.horizontal_space?
            offset += 1
            next
          end
        end
        token = item.as?(ParseToken)
        return offset if token && token.kind.pipe?

        return nil
      end
      nil
    end

    private def skip_header_spacing : Nil
      while trivia = @session.raw_item_at(0).as?(ParseTrivia)
        break unless trivia.kind.horizontal_space? || trivia.kind.newline?
        @session.advance_raw(1)
      end
    end

    private def header_item_token(message : String) : ParseToken
      item = @session.raw_item_at(0)
      unless token = item.as?(ParseToken)
        # Preserve lexical errors and unsupported-source boundaries at the
        # current cursor before reporting a grammar-level header refusal.
        if error = item.as?(ParseLexError)
          @session.current_item
        end
        if unsupported = item.as?(ParseUnsupported)
          @session.current_item
        end
        @session.unsupported(item.try(&.span) || @session.eof_span, message)
      end
      token
    end

    private def valid_parameter_name?(name : String) : Bool
      return false unless name == "_" || ContextualNameGrammar.simple_local_block_parameter_name?(name)
      return false if name.ends_with?('?') || name.ends_with?('!')

      SyntaxSourceLayout.new(@session.revision).valid_identifier_spelling?(name, allow_suffix: false)
    end
  end
end
