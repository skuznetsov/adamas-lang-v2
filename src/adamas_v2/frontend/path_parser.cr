module AdamasV2
  # Shared source-owned constant-path grammar for expressions and types.
  private class PathParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse(
      description : String,
      stop_at_nominal_compound_assignment : Bool = false,
      yield_before_multiplicative : Bool = false,
    ) : NodeRef
      @session.skip_horizontal_and_comments
      first = @session.current_item
      unless first
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected a #{description} path")
      end

      absolute = false
      start_byte = first.span.start_byte
      if separator = first.as?(ParseToken)
        if separator.kind.double_colon?
          absolute = true
          @session.consume_item
          start_byte = separator.span.start_byte
          require_path_segment!(description)
        end
      end

      segments = [] of NodeRef
      loop do
        token = @session.current_token
        unless token
          @session.refuse_line_break_before_path!
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a #{description} path segment")
        end
        unless token.kind.constant?
          if segments.empty? && token.value == "*" && description == "method parameter"
            @session.unsupported(token.span, "splat parameter types are outside the parser slice")
          end
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected a constant path segment for #{description}")
        end
        @session.consume_item
        segments << @session.append(SyntaxNodeKind::PathSegment, token.span, name: token.value)

        if stop_at_nominal_compound_assignment &&
           @session.nominal_constant_compound_assignment_ahead?(@session.span_for(segments.last).end_byte)
          break
        end

        if yield_before_multiplicative && @session.multiplicative_operator_candidate_after?(
             @session.span_for(segments.last).end_byte,
             segments.last
           ) { segments.last }
          break
        end

        separator = @session.current_token
        break unless separator && separator.kind.double_colon?
        unless separator.span.start_byte == @session.span_for(segments.last).end_byte
          @session.reject(separator.span, ParseIssueCode::UnexpectedToken, "'::' must directly follow the path segment before it")
        end
        @session.consume_item
        require_path_segment!(description)
      end

      @session.append(
        SyntaxNodeKind::Path,
        @session.source_span(start_byte, @session.span_for(segments.last).end_byte),
        children: segments,
        path_is_absolute: absolute
      )
    end

    private def require_path_segment!(description : String) : Nil
      token = @session.current_token
      unless token && token.kind.constant?
        @session.refuse_line_break_before_path!
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected a #{description} path segment")
      end
    end
  end
end
