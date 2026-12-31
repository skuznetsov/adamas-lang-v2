module AdamasV2
  # Parses one deliberately small Proc-literal shape while leaving expression
  # precedence and body atoms with ExpressionParser.
  private class ProcLiteralParser
    @session : ParseSession
    @types : TypeParser
    @layout : SyntaxSourceLayout
    @parse_statements : StatementContinuation

    def initialize(
      @session : ParseSession,
      @types : TypeParser,
      @parse_statements : StatementContinuation,
    )
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse(
      arrow : ParseToken,
      context : StatementContext,
      statement_continuation : StatementContinuation? = nil,
    ) : NodeRef
      @session.reject(arrow.span, ParseIssueCode::UnexpectedToken, "expected a Proc arrow") unless arrow.kind.proc_arrow?
      @session.consume_item
      @session.with_nesting(arrow.span, "Proc literal") do
        parse_after_arrow(arrow, statement_continuation || @parse_statements)
      end
    end

    private def parse_after_arrow(arrow : ParseToken, statement_continuation : StatementContinuation) : NodeRef
      arrow_ref = @session.append(SyntaxNodeKind::ProcLiteralArrow, arrow.span)
      parameter_refs = [] of NodeRef
      parameter_names = [] of String

      if parenthesized_parameters_follow?(arrow.span.end_byte)
        opening = same_line_token_after!(
          arrow.span.end_byte,
          "Proc literals require a parenthesized typed parameter list",
          ParseIssueCode::ExpectedExpression
        )
        unless opening.kind.left_paren?
          @session.unsupported(opening.span, "Proc parameter list must begin with '('")
        end
        @session.consume_item

        parameter_refs, parameter_names, closing = parse_parameters(opening)
        if newline = first_line_terminator(arrow.span.end_byte, closing.span.end_byte)
          @session.unsupported(newline, "Proc parameter signatures cannot contain a line break")
        end
        if comment = first_comment(arrow.span.end_byte, closing.span.end_byte)
          @session.unsupported(comment, "Proc parameter signatures cannot contain comments")
        end
      end

      body_ref = parse_body(parameter_names, statement_continuation)
      body_span = @session.span_for(body_ref)

      children = [arrow_ref] of NodeRef
      children.concat(parameter_refs)
      children << body_ref
      @session.append(
        SyntaxNodeKind::ProcLiteral,
        @session.source_span(arrow.span.start_byte, body_span.end_byte),
        children: children
      )
    end

    private def parse_parameters(opening : ParseToken) : Tuple(Array(NodeRef), Array(String), ParseToken)
      parameter_refs = [] of NodeRef
      parameter_names = [] of String
      name_spans = {} of String => SourceSpan

      token = same_line_token_after!(
        opening.span.end_byte,
        "Proc parameter lists cannot be multiline",
        ParseIssueCode::ExpectedRightParen
      )
      if token.kind.right_paren?
        @session.consume_item
        return {parameter_refs, parameter_names, token}
      end
      unless horizontal_only?(opening.span.end_byte, token.span.start_byte)
        @session.unsupported(token.span, "Proc parameter list layout is outside the single-line slice")
      end

      loop do
        unless token.kind.identifier?
          if token.kind.in?(LexTokenKind::Underscore, LexTokenKind::Star, LexTokenKind::BitwiseAnd, LexTokenKind::InstanceVariable)
            @session.unsupported(token.span, "Proc parameter form is outside the typed Path parameter slice")
          end
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "expected a typed Proc parameter name")
        end
        unless @layout.valid_identifier_spelling?(token.value, allow_suffix: false)
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "invalid Proc parameter name")
        end
        if name_spans.has_key?(token.value)
          @session.reject(token.span, ParseIssueCode::UnexpectedToken, "duplicate Proc parameter #{token.value}")
        end
        name_spans[token.value] = token.span
        parameter_names << token.value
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
        unless colon
          unless @session.language_profile.experimental_adamas?
            item = @session.current_item
            @session.unsupported(item ? item.span : token.span, "Proc parameters require explicit type restrictions")
          end
          if !parameter_refs.empty?
            @session.unsupported(token.span, "bare Proc parameters are limited to one unary parameter")
          end
          delimiter = same_line_token_after!(
            token.span.end_byte,
            "a bare Proc parameter must be the only parameter",
            ParseIssueCode::ExpectedRightParen
          )
          unless horizontal_only?(token.span.end_byte, delimiter.span.start_byte)
            @session.unsupported(delimiter.span, "bare Proc parameter delimiter layout is outside the single-line slice")
          end
          unless delimiter.kind.right_paren?
            @session.unsupported(delimiter.span, "bare Proc parameters are limited to one unary parameter")
          end

          parameter_refs << @session.append(
            SyntaxNodeKind::ProcLiteralParameter,
            token.span,
            name: token.value,
            name_span: token.span
          )
          @session.consume_item
          return {parameter_refs, parameter_names, delimiter}
        end

        @session.with_scan_decision(LexScanDecision::TypeSyntax) do
          same_line_token_after!(
            colon.span.end_byte,
            "Proc parameter type must follow its colon on the same line",
            ParseIssueCode::UnexpectedToken
          )
        end
        type = @types.parse("Proc parameter")
        type_span = @session.span_for(type)
        unless valid_parameter_colon_layout?(token.span, colon.span, type_span)
          @session.unsupported(colon.span, "Proc parameter type annotation layout is outside the single-line slice")
        end

        parameter_span = @session.source_span(token.span.start_byte, type_span.end_byte)
        parameter_refs << @session.append(
          SyntaxNodeKind::ProcLiteralParameter,
          parameter_span,
          name: token.value,
          children: [type],
          name_span: token.span
        )

        delimiter = same_line_token_after!(
          type_span.end_byte,
          "Proc parameter list requires a closing ')'",
          ParseIssueCode::ExpectedRightParen
        )
        unless horizontal_only?(type_span.end_byte, delimiter.span.start_byte)
          @session.unsupported(delimiter.span, "Proc parameter delimiter layout is outside the single-line slice")
        end
        if delimiter.kind.right_paren?
          @session.consume_item
          return {parameter_refs, parameter_names, delimiter}
        end
        unless delimiter.kind.comma?
          @session.unsupported(delimiter.span, "Proc parameter-list form is outside the typed positional slice")
        end
        comma = delimiter
        @session.consume_item
        next_token = same_line_token_after!(
          comma.span.end_byte,
          "Proc parameter list cannot end with a comma",
          ParseIssueCode::ExpectedRightParen
        )
        unless horizontal_only?(comma.span.end_byte, next_token.span.start_byte)
          @session.unsupported(next_token.span, "Proc parameter layout is outside the single-line slice")
        end
        if next_token.kind.right_paren?
          @session.unsupported(comma.span, "trailing Proc parameter commas are outside the slice")
        end
        token = next_token
      end
    end

    private def parse_body(
      parameter_names : Array(String),
      statement_continuation : StatementContinuation,
    ) : NodeRef
      @session.with_brace_call_block_tokens do
        opening = proc_body_opening_after!
        if opening.kind.left_brace?
          @session.consume_item
          statements = parse_proc_body_statements(parameter_names) do |body_parser|
            body_parser.parse_until_right_brace(
              statement_continuation,
              "Proc literal",
              StatementContext::ProcBody,
              StatementSlot::ProcLiteralBody
            )
          end
          @session.skip_horizontal_and_comments
          closing = @session.current_token
          unless closing && closing.kind.right_brace?
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::ExpectedRightParen, "expected '}' after Proc literal body")
          end
          @session.consume_item
          @session.append(
            SyntaxNodeKind::ProcLiteralBody,
            @session.source_span(opening.span.start_byte, closing.span.end_byte),
            children: statements
          )
        elsif opening.kind.keyword? && opening.value == "do"
          @session.consume_item
          statements = parse_proc_body_statements(parameter_names) do |body_parser|
            body_parser.parse_until_end(
              statement_continuation,
              "Proc literal",
              StatementContext::ProcBody,
              StatementSlot::ProcLiteralBody
            )
          end
          @session.skip_horizontal_and_comments
          closing = @session.current_token
          unless closing && closing.kind.keyword? && closing.value == "end"
            item = @session.current_item
            @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::UnexpectedToken, "expected 'end' after Proc literal body")
          end
          @session.consume_item
          @session.append(
            SyntaxNodeKind::ProcLiteralBody,
            @session.source_span(opening.span.start_byte, closing.span.end_byte),
            children: statements
          )
        elsif opening.kind.colon?
          @session.reject_compact_crystal_result_type_symbol!(opening, following_offset: 1)
          @session.unsupported(opening.span, "Proc literal result annotations are outside the supported slice")
        else
          @session.unsupported(opening.span, "Proc literal body form is outside the braced and do/end slice")
        end
      end
    end

    private def parse_proc_body_statements(
      parameter_names : Array(String),
      &parse : StatementBodyParser -> Array(NodeRef)
    ) : Array(NodeRef)
      @session.with_proc_literal_body_scope do
        @session.with_proc_literal_binding_scope(parameter_names) do
          yield StatementBodyParser.new(@session)
        end
      end
    end

    # Proc bodies may follow omitted, empty, typed, or one inferred unary
    # formal after the shared header separator. Shape validation authenticates
    # the exact gap.
    private def proc_body_opening_after! : ParseToken
      @session.skip_horizontal_and_comments
      loop do
        item = @session.current_item
        unless item
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "Proc literals require a body after the arrow or formal list")
        end
        if trivia = item.as?(ParseTrivia)
          unless trivia.kind.newline?
            @session.unsupported(trivia.span, "Proc literal body separator is outside the supported layout")
          end
          @session.consume_item
          @session.skip_horizontal_and_comments
          next
        end
        token = item.as?(ParseToken)
        unless token
          @session.unsupported(item.span, "Proc literal body form is outside the supported slice")
        end
        return token
      end
    end

    # Decide whether this is the existing parenthesized-formal production by
    # inspecting only horizontal source trivia. In particular, do not demand
    # a token at the body start before parse_body selects brace-call scanning.
    private def parenthesized_parameters_follow?(start_byte : Int64) : Bool
      cursor = start_byte
      revision = @session.revision
      while cursor < revision.byte_size && revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor < revision.byte_size && revision.byte_at(cursor) == '('.ord.to_u8
    end

    private def same_line_token_after!(
      previous_end : Int64,
      message : String,
      missing_code : ParseIssueCode,
    ) : ParseToken
      @session.skip_horizontal_and_comments
      item = @session.current_item
      unless item
        @session.reject(@session.eof_span, missing_code, message)
      end
      if trivia = item.as?(ParseTrivia)
        if trivia.kind.newline?
          @session.unsupported(trivia.span, message)
        end
        @session.unsupported(trivia.span, message)
      end
      token = item.as?(ParseToken)
      unless token
        @session.unsupported(item.span, message)
      end
      unless @layout.line_terminator_free?(previous_end, token.span.start_byte)
        @session.unsupported(token.span, message)
      end
      token
    end

    private def valid_parameter_colon_layout?(name : SourceSpan, colon : SourceSpan, type : SourceSpan) : Bool
      return false unless name.end_byte <= colon.start_byte && colon.end_byte <= type.start_byte
      return false unless @layout.line_terminator_free?(name.end_byte, type.start_byte)
      return false unless horizontal_only?(name.end_byte, colon.start_byte)
      return false unless horizontal_only?(colon.end_byte, type.start_byte)
      return false unless colon.end_byte > colon.start_byte
      true
    end

    private def horizontal_only?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte > end_byte
      cursor = start_byte
      while cursor < end_byte
        return false unless @session.revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def first_line_terminator(start_byte : Int64, end_byte : Int64) : SourceSpan?
      cursor = start_byte
      while cursor < end_byte
        byte = @session.revision.byte_at(cursor)
        if byte == 0x0d_u8
          finish = cursor + 1
          finish += 1 if finish < end_byte && @session.revision.byte_at(finish) == 0x0a_u8
          return @session.source_span(cursor, finish)
        elsif byte == 0x0a_u8
          return @session.source_span(cursor, cursor + 1)
        end
        cursor += 1
      end
      nil
    end

    private def first_comment(start_byte : Int64, end_byte : Int64) : SourceSpan?
      cursor = start_byte
      while cursor < end_byte
        return @session.source_span(cursor, cursor + 1) if @session.revision.byte_at(cursor) == 0x23_u8
        cursor += 1
      end
      nil
    end
  end
end
