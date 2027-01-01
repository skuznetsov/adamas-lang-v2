module AdamasV2
  # Parses block formals in nominal method signatures while delegating the
  # nested input and output types of typed ones to the shared type parser.
  private class MethodBlockParameterParser
    @session : ParseSession
    @expressions : ExpressionParser
    @layout : SyntaxSourceLayout
    @bare_proc_types : BareProcTypeParser

    def initialize(@session : ParseSession, @expressions : ExpressionParser)
      @layout = SyntaxSourceLayout.new(@session.revision)
      @bare_proc_types = BareProcTypeParser.new(@session)
    end

    def parse!(ampersand : ParseToken) : Tuple(NodeRef, String?, NodeRef?)
      unless ampersand.kind.bitwise_and?
        @session.reject(ampersand.span, ParseIssueCode::UnexpectedToken, "expected '&' before a method block parameter")
      end
      @session.consume_item
      return {append_untyped(ampersand, nil), nil, nil} if list_ends_on_later_line?

      # Select TypeColon only while demanding the first token so `& :` is
      # distinguished from malformed missing-name forms in ambient mode.
      first = @session.with_scan_decision(LexScanDecision::TypeColon) do
        candidate = token_after_gap!(ampersand.span.end_byte, "expected a named method block parameter after '&'", ParseIssueCode::ExpectedExpression)
        if candidate.kind.proc_arrow?
          @session.reject(candidate.span, ParseIssueCode::ExpectedExpression, "expected a method block parameter name after '&'")
        end
        # An anonymous `& :` needs the colon token to be consumed while the
        # TypeColon scan decision is still active. Otherwise restoring the
        # ambient decision can rescan it as an unsupported suffix.
        @session.consume_item if candidate.kind.colon?
        candidate
      end
      if first.kind.right_paren?
        return {append_untyped(ampersand, nil), nil, nil}
      end
      if first.kind.comma?
        @session.reject(first.span, ParseIssueCode::UnexpectedToken, "a bare anonymous method block parameter must be final")
      end
      name : ParseToken? = nil
      colon : ParseToken? = nil
      if first.kind.colon?
        unless first.span.start_byte > ampersand.span.end_byte && gap_valid?(ampersand.span.end_byte, first.span.start_byte)
          @session.unsupported(first.span, "anonymous typed method block parameters require '& :'")
        end
        colon = first
      else
        unless first.span.start_byte == ampersand.span.end_byte
          @session.unsupported(@session.source_span(ampersand.span.end_byte, first.span.start_byte), "spaces after '&' are outside the measured method block parameter syntax")
        end
        unless first.kind.identifier? && @layout.valid_identifier_spelling?(first.value, allow_suffix: false)
          @session.unsupported(first.span, "method block parameter name form is outside the typed named slice")
        end
        name = first
        @session.consume_item
        colon = @session.with_scan_decision(LexScanDecision::TypeColon) do
          candidate = @session.current_token
          if candidate && candidate.kind.colon?
            @session.consume_item
            candidate
          else
            nil
          end
        end
      end
      unless colon
        if name
          candidate = @session.current_token
          if list_ends_on_later_line? || candidate.try(&.kind.right_paren?)
            return {append_untyped(ampersand, name), name.value, nil}
          elsif candidate && candidate.kind.comma?
            @session.reject(candidate.span, ParseIssueCode::UnexpectedToken, "method block parameter must be final")
          elsif candidate && candidate.kind.assign?
            @session.unsupported(name.span, "defaulted method block parameters are outside the parser slice")
          end
        else
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "anonymous method block parameter requires ':'")
        end
        item = @session.current_item
        @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "typed method block parameter requires ':'")
      end
      name_end = name.try(&.span.end_byte) || colon.span.start_byte
      unless gap_valid?(name_end, colon.span.start_byte)
        @session.unsupported(colon.span, "method block parameter annotation layout is outside the measured slice")
      end

      output_ref : NodeRef? = nil
      current = token_after_gap!(colon.span.end_byte, "expected a Proc input type or '->' after method block parameter ':'", ParseIssueCode::ExpectedExpression)
      first_input = if current.kind.proc_arrow?
                      nil
                    else
                      @expressions.parse_type("method block Proc input", StatementContext::MethodBody, allow_trailing_proc_arrow: true)
                    end
      proc_result = @bare_proc_types.parse(
        first_input,
        -> { false },
        ->(input : NodeRef, count : Int32) { proc_input_delimiter(input, count) },
        ->(comma_end : Int64, count : Int32) { proc_input_after_comma(comma_end, count) },
        ->(arrow : ParseToken) do
          output_ref = parse_proc_output(arrow)
        end,
        "expected ',' or '->' after method block Proc input"
      )

      unless proc_result.proc_type?
        restriction = proc_result.type_ref
        restriction_end = @session.span_for(restriction).end_byte
        formal = @session.append(
          SyntaxNodeKind::MethodBlockParameter,
          @session.source_span(ampersand.span.start_byte, restriction_end),
          name: name.try(&.value),
          children: [restriction],
          name_span: name.try(&.span),
          header_span: ampersand.span
        )
        return {formal, name.try(&.value), restriction}
      end

      proc_type = proc_result.type_ref

      if output_ref
        output_end = @session.span_for(output_ref.not_nil!).end_byte
        @session.skip_horizontal_and_comments
        if trailing = @session.current_item
          if trailing_token = trailing.as?(ParseToken)
            unless gap_valid?(output_end, trailing_token.span.start_byte)
              @session.unsupported(trailing_token.span, "method block Proc output layout is outside the measured slice")
            end
            if unsupported_type_continuation?(trailing_token)
              @session.unsupported(trailing_token.span, "method block Proc output continuation is outside the measured type slice")
            end
          elsif trailing.as?(ParseTrivia).try(&.kind.newline?)
            output_node = output_ref.try { |ref| @session.node_for(ref) }
            unless output_node && output_node.kind.common_type_root? && gap_valid?(output_end, trailing.span.start_byte) &&
                   trailing.span.end_byte == trailing.span.start_byte + 1 &&
                   @session.revision.byte_at(trailing.span.start_byte) == 0x0a_u8
              @session.unsupported(trailing.span, "multiline method block Proc syntax is outside the measured header layout")
            end
          end
        end
      end

      proc_end = @session.span_for(proc_type).end_byte
      formal = @session.append(
        SyntaxNodeKind::MethodBlockParameter,
        @session.source_span(ampersand.span.start_byte, proc_end),
        name: name.try(&.value),
        children: [proc_type],
        name_span: name.try(&.span),
        header_span: ampersand.span
      )
      {formal, name.try(&.value), proc_type}
    end

    private def append_untyped(ampersand : ParseToken, name : ParseToken?) : NodeRef
      formal_end = name.try(&.span.end_byte) || ampersand.span.end_byte
      @session.append(
        SyntaxNodeKind::MethodBlockParameter,
        @session.source_span(ampersand.span.start_byte, formal_end),
        name: name.try(&.value),
        name_span: name.try(&.span),
        header_span: ampersand.span
      )
    end

    # Peeks only, so that a colon after the formal is still scanned in type
    # mode. The caller checks the layout between the formal and ')'.
    private def list_ends_on_later_line? : Bool
      offset = 0
      later_line = false
      while trivia = @session.raw_item_at(offset).as?(ParseTrivia)
        if trivia.kind.line_continuation?
          @session.unsupported(trivia.span, "line continuations after a method block parameter are outside the parser slice")
        end
        later_line ||= trivia.kind.newline?
        offset += 1
      end
      return false unless later_line

      @session.raw_item_at(offset).as?(ParseToken).try(&.kind.right_paren?) || false
    end

    private def proc_input_delimiter(input : NodeRef, count : Int32) : ParseToken
      input_end = @session.span_for(input).end_byte
      delimiter = if count == 1
                    token_after_type_gap!(input_end, "expected ',' or '->' after method block Proc input", ParseIssueCode::ExpectedExpression)
                  else
                    token_after_gap!(input_end, "expected ',' or '->' after method block Proc input", ParseIssueCode::ExpectedExpression)
                  end
      if unsupported_type_continuation?(delimiter)
        @session.unsupported(delimiter.span, "method block Proc input continuation is outside the measured type slice")
      end
      delimiter
    end

    private def proc_input_after_comma(comma_end : Int64, count : Int32) : NodeRef
      following = token_after_gap!(comma_end, "expected a Proc input after ','", ParseIssueCode::ExpectedExpression)
      if following.kind.right_paren?
        message = count == 1 ? "a typed method block parameter cannot have a trailing comma" : "expected a Proc input after ','"
        @session.reject(following.span, ParseIssueCode::UnexpectedToken, message)
      end
      if following.kind.proc_arrow?
        @session.reject(following.span, ParseIssueCode::ExpectedExpression, "expected a Proc input after ','")
      end
      @expressions.parse_type("method block Proc input", StatementContext::MethodBody, allow_trailing_proc_arrow: true)
    end

    private def parse_proc_output(arrow : ParseToken) : NodeRef?
      @session.skip_horizontal_and_comments
      following = @session.current_item
      if following
        token = following.as?(ParseToken)
        if token && token.kind.in?(LexTokenKind::RightParen, LexTokenKind::Comma, LexTokenKind::Assign)
          unless gap_valid?(arrow.span.end_byte, token.span.start_byte)
            @session.unsupported(token.span, "method block Proc output layout is outside the measured slice")
          end
          return nil
        elsif following.as?(ParseTrivia).try(&.kind.newline?)
          @session.unsupported(following.span, "multiline method block Proc syntax is outside the measured header layout")
        else
          unless token && gap_valid?(arrow.span.end_byte, token.span.start_byte)
            @session.unsupported(following.span, "method block Proc output layout is outside the measured slice")
          end
          return @expressions.parse_type("method block Proc output", StatementContext::MethodBody)
        end
      end

      @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' after method block Proc type")
    end

    private def token_after_gap!(start_byte : Int64, message : String, code : ParseIssueCode) : ParseToken
      @session.skip_horizontal_and_comments
      item = @session.current_item
      token = item.as?(ParseToken)
      unless token
        if item && item.as?(ParseTrivia).try(&.kind.newline?)
          @session.unsupported(item.span, "multiline method block Proc syntax is outside the measured header layout")
        end
        span = item ? item.span : @session.eof_span
        @session.reject(span, code, message)
      end
      unless gap_valid?(start_byte, token.span.start_byte)
        @session.unsupported(@session.source_span(start_byte, token.span.start_byte), "method block Proc syntax must use the admitted header layout")
      end
      token
    end

    private def token_after_type_gap!(start_byte : Int64, message : String, code : ParseIssueCode) : ParseToken
      offset = 0
      while item = @session.raw_item_at(offset)
        break unless item.is_a?(ParseTrivia)
        offset += 1
      end
      if closing = @session.raw_item_at(offset).as?(ParseToken)
        return closing if closing.kind.right_paren?
      end

      token_after_gap!(start_byte, message, code)
    end

    private def gap_valid?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte < 0 || start_byte > end_byte || end_byte > @session.revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        byte = @session.revision.byte_at(cursor)
        return false unless byte.in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def unsupported_type_continuation?(token : ParseToken) : Bool
      token.kind.in?(LexTokenKind::Question, LexTokenKind::Pipe, LexTokenKind::LeftParen,
        LexTokenKind::DoubleColon, LexTokenKind::Dot)
    end
  end
end
