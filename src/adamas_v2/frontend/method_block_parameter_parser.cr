module AdamasV2
  # Parses the measured typed block-formal subset used in nominal method
  # signatures. Proc types here are deliberately narrower than general types.
  private class MethodBlockParameterParser
    @session : ParseSession
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse!(ampersand : ParseToken) : Tuple(NodeRef, String?, NodeRef?)
      unless ampersand.kind.bitwise_and?
        @session.reject(ampersand.span, ParseIssueCode::UnexpectedToken, "expected '&' before a method block parameter")
      end
      @session.consume_item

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
        formal = @session.append(
          SyntaxNodeKind::MethodBlockParameter,
          ampersand.span,
          header_span: ampersand.span
        )
        return {formal, nil, nil}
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
          if candidate = @session.current_token
            if candidate.kind.in?(LexTokenKind::RightParen, LexTokenKind::Comma, LexTokenKind::Assign)
              @session.unsupported(name.span, "untyped and defaulted method block parameters are outside the typed named slice")
            end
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

      current = token_after_gap!(colon.span.end_byte, "expected a Proc input type or '->' after method block parameter ':'", ParseIssueCode::ExpectedExpression)
      input_refs = [] of NodeRef
      if !current.kind.proc_arrow?
        loop do
          unless current.kind.constant?
            @session.unsupported(current.span, "method block Proc types require relative Path inputs")
          end
          input = parse_relative_path!("method block Proc input")
          input_refs << input
          current = token_after_gap!(@session.span_for(input).end_byte, "expected ',' or '->' after method block Proc input", ParseIssueCode::ExpectedExpression)
          break if current.kind.proc_arrow?
          @session.unsupported(current.span, "composed method block Proc input types are outside the measured Path-only slice") if outside_path_continuation?(current)
          if input_refs.size == 1 && current.kind.right_paren?
            @session.unsupported(current.span, "bare method block type restrictions without '->' are outside the measured Proc notation slice")
          end
          unless current.kind.comma?
            @session.reject(current.span, ParseIssueCode::UnexpectedToken, "expected ',' or '->' after method block Proc input")
          end
          comma = current
          @session.consume_item
          current = token_after_gap!(comma.span.end_byte, "expected a Proc input after ','", ParseIssueCode::ExpectedExpression)
          if input_refs.size == 1 && current.kind.right_paren?
            @session.unsupported(current.span, "bare method block type restrictions with a trailing comma are outside the measured Proc notation slice")
          end
          unless current.kind.constant?
            @session.reject(current.span, ParseIssueCode::ExpectedExpression, "expected a Proc input after ','")
          end
        end
      end

      arrow = current
      unless arrow.kind.proc_arrow?
        @session.reject(arrow.span, ParseIssueCode::UnexpectedToken, "expected '->' after method block Proc inputs")
      end
      @session.consume_item

      @session.skip_horizontal_and_comments
      following = @session.current_item
      output_ref : NodeRef? = nil
      if following
        token = following.as?(ParseToken)
        if token && token.kind.constant?
          unless gap_valid?(arrow.span.end_byte, token.span.start_byte)
            @session.unsupported(token.span, "method block Proc output layout is outside the measured slice")
          end
          output_ref = parse_relative_path!("method block Proc output")
        elsif token && token.kind.underscore?
          unless name.nil? && input_refs.empty?
            @session.unsupported(token.span, "wildcard Proc output is supported only for anonymous zero-input method block formals")
          end
          unless gap_valid?(arrow.span.end_byte, token.span.start_byte)
            @session.unsupported(token.span, "method block Proc output layout is outside the measured slice")
          end
          @session.consume_item
          output_ref = @session.append(SyntaxNodeKind::WildcardType, token.span)
        elsif token && token.kind.in?(LexTokenKind::RightParen, LexTokenKind::Comma, LexTokenKind::Assign)
          unless gap_valid?(arrow.span.end_byte, token.span.start_byte)
            @session.unsupported(token.span, "method block Proc output layout is outside the measured slice")
          end
        elsif following.as?(ParseTrivia).try(&.kind.newline?) || (token && outside_path_continuation?(token))
          @session.unsupported(following.span, "composed method block Proc output types are outside the measured Path-only slice")
        else
          @session.reject(following.span, ParseIssueCode::UnexpectedToken, "expected a relative Path Proc output or the end of the method block type")
        end
      else
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' after method block Proc type")
      end

      if output_ref.nil?
        unless name && input_refs.size == 1
          @session.unsupported(arrow.span, "omitted Proc output is measured only for one-input method block types")
        end
      end
      if input_refs.empty? && output_ref.nil?
        @session.unsupported(arrow.span, "zero-input method block Proc types require an explicit output")
      end
      if output_ref
        output_end = @session.span_for(output_ref.not_nil!).end_byte
        @session.skip_horizontal_and_comments
        if trailing = @session.current_item
          if trailing_token = trailing.as?(ParseToken)
            unless gap_valid?(output_end, trailing_token.span.start_byte)
              @session.unsupported(trailing_token.span, "method block Proc output layout is outside the measured slice")
            end
            if outside_path_continuation?(trailing_token)
              @session.unsupported(trailing_token.span, "composed method block Proc output types are outside the measured Path-only slice")
            end
          elsif trailing.as?(ParseTrivia).try(&.kind.newline?)
            output = output_ref.try { |ref| @session.node_for(ref) }
            unless output && output.kind.path? && gap_valid?(output_end, trailing.span.start_byte) &&
                   trailing.span.end_byte == trailing.span.start_byte + 1 &&
                   @session.revision.byte_at(trailing.span.start_byte) == 0x0a_u8
              @session.unsupported(trailing.span, "multiline method block Proc syntax is outside the measured header layout")
            end
          end
        end
      end

      inputs_start = input_refs.first?.try { |ref| @session.span_for(ref).start_byte } || arrow.span.start_byte
      inputs_end = input_refs.last?.try { |ref| @session.span_for(ref).end_byte } || arrow.span.start_byte
      inputs = @session.append(
        SyntaxNodeKind::ProcTypeInputs,
        @session.source_span(inputs_start, inputs_end),
        children: input_refs
      )
      proc_end = output_ref.try { |ref| @session.span_for(ref).end_byte } || arrow.span.end_byte
      proc_children = [inputs] of NodeRef
      proc_children << output_ref.not_nil! if output_ref
      proc_type = @session.append(
        SyntaxNodeKind::ProcType,
        @session.source_span(inputs_start, proc_end),
        children: proc_children,
        header_span: arrow.span
      )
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

    private def parse_relative_path!(description : String) : NodeRef
      ref = PathParser.new(@session).parse(description)
      node = @session.node_for(ref)
      unless node.kind.path? && !node.path_is_absolute && node.children.size == 1
        @session.unsupported(node.span, "#{description} must be one relative Path segment")
      end
      ref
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

    private def outside_path_continuation?(token : ParseToken) : Bool
      token.kind.in?(LexTokenKind::Question, LexTokenKind::Pipe, LexTokenKind::LeftParen,
        LexTokenKind::DoubleColon, LexTokenKind::Dot)
    end
  end
end
