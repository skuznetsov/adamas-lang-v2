module AdamasV2
  # Parses one deliberately small Proc-literal shape while leaving expression
  # precedence and body atoms with ExpressionParser.
  private class ProcLiteralParser
    @session : ParseSession
    @types : TypeParser
    @layout : SyntaxSourceLayout
    @parse_expression : Proc(StatementContext, NodeRef)

    def initialize(
      @session : ParseSession,
      @types : TypeParser,
      @parse_expression : Proc(StatementContext, NodeRef),
    )
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse(arrow : ParseToken, context : StatementContext) : NodeRef
      @session.reject(arrow.span, ParseIssueCode::UnexpectedToken, "expected a Proc arrow") unless arrow.kind.proc_arrow?
      if @session.in_call_block_scope?
        @session.unsupported(arrow.span, "Proc literals inside call-block bodies are outside the owner slice")
      end
      @session.consume_item
      @session.with_nesting(arrow.span, "Proc literal") do
        parse_after_arrow(arrow, context)
      end
    end

    private def parse_after_arrow(arrow : ParseToken, context : StatementContext) : NodeRef
      arrow_ref = @session.append(SyntaxNodeKind::ProcLiteralArrow, arrow.span)
      opening = same_line_token_after!(
        arrow.span.end_byte,
        "Proc literals require a parenthesized typed parameter list",
        ParseIssueCode::ExpectedExpression
      )
      unless opening.kind.left_paren?
        @session.unsupported(opening.span, "function-pointer Proc syntax is outside the Proc-literal slice")
      end
      unless horizontal_only?(arrow.span.end_byte, opening.span.start_byte)
        @session.unsupported(opening.span, "Proc arrow and parameter list must be adjacent or horizontally separated")
      end
      @session.consume_item

      parameter_refs, parameter_names, closing = parse_parameters(opening)
      if newline = first_line_terminator(arrow.span.end_byte, closing.span.end_byte)
        @session.unsupported(newline, "Proc parameter signatures cannot contain a line break")
      end
      if comment = first_comment(arrow.span.end_byte, closing.span.end_byte)
        @session.unsupported(comment, "Proc parameter signatures cannot contain comments")
      end
      body_ref = parse_braced_body(arrow, closing, parameter_names, context)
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
        @session.unsupported(token.span, "empty Proc parameter lists are outside the Proc-literal slice")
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
          item = @session.current_item
          @session.unsupported(item ? item.span : token.span, "Proc parameters require explicit type restrictions")
        end

        same_line_token_after!(
          colon.span.end_byte,
          "Proc parameter type must follow its colon on the same line",
          ParseIssueCode::UnexpectedToken
        )
        parsed_type = @types.parse_with_details("Proc parameter", TypeParsePosition::Default)
        type_span = @session.span_for(parsed_type.ref)
        unless @session.path_or_one_nilable_path?(parsed_type.ref)
          @session.unsupported(type_span, "Proc parameter type must be a Path or one NilableType(Path)")
        end
        unless valid_parameter_colon_layout?(token.span, colon.span, type_span)
          @session.unsupported(colon.span, "Proc parameter type annotation layout is outside the single-line slice")
        end

        parameter_span = @session.source_span(token.span.start_byte, type_span.end_byte)
        parameter_refs << @session.append(
          SyntaxNodeKind::ProcLiteralParameter,
          parameter_span,
          name: token.value,
          children: [parsed_type.ref],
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

    private def parse_braced_body(
      arrow : ParseToken,
      closing_parameters : ParseToken,
      parameter_names : Array(String),
      context : StatementContext,
    ) : NodeRef
      @session.with_brace_call_block_tokens do
        opening = same_line_token_after!(
          closing_parameters.span.end_byte,
          "Proc literals require a same-line braced body",
          ParseIssueCode::ExpectedExpression
        )
        unless opening.kind.left_brace?
          if opening.kind.keyword? && opening.value == "do"
            @session.unsupported(opening.span, "do/end Proc bodies are outside the braced Proc-literal slice")
          end
          @session.unsupported(opening.span, "Proc literal body form is outside the same-line braced slice")
        end
        unless horizontal_only?(closing_parameters.span.end_byte, opening.span.start_byte)
          @session.unsupported(opening.span, "Proc parameters and body must be separated by horizontal space only")
        end
        @session.consume_item

        first = same_line_token_after!(
          opening.span.end_byte,
          "Proc literal body must remain on one line",
          ParseIssueCode::ExpectedExpression
        )
        if first.kind.right_brace?
          @session.reject(first.span, ParseIssueCode::ExpectedExpression, "expected one Proc body expression")
        end

        expression = @session.with_proc_literal_body_scope do
          @session.with_proc_literal_binding_scope(parameter_names) do
            @parse_expression.call(context)
          end
        end
        expression_node = @session.node_for(expression)
        unless valid_body_expression?(expression_node, parameter_names)
          @session.unsupported(expression_node.span, "Proc body expression form is outside the single-expression slice")
        end
        expression_span = @session.span_for(expression)
        closing = same_line_token_after!(
          expression_span.end_byte,
          "Proc literal body must end with '}' on the same line",
          ParseIssueCode::ExpectedRightParen
        )
        unless closing.kind.right_brace?
          @session.unsupported(closing.span, "Proc literal body must contain exactly one expression")
        end
        unless horizontal_only?(opening.span.end_byte, expression_span.start_byte) &&
               horizontal_only?(expression_span.end_byte, closing.span.start_byte)
          @session.unsupported(closing.span, "Proc body delimiters must have horizontal-only gaps")
        end
        if newline = first_line_terminator(arrow.span.start_byte, closing.span.end_byte)
          @session.unsupported(newline, "multiline Proc literals are outside the SourceSpan slice")
        end
        @session.consume_item
        @session.append(
          SyntaxNodeKind::ProcLiteralBody,
          @session.source_span(opening.span.start_byte, closing.span.end_byte),
          children: [expression]
        )
      end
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

    private def valid_body_expression?(node : SyntaxNode, parameter_names : Array(String)) : Bool
      case node.kind
      when .var?, .number_literal?
        node.children.empty? && (node.kind.number_literal? || parameter_names.includes?(node.name.to_s))
      when .call?
        if node.call_form == CallForm::Operator && node.name == "+" && node.children.size == 2
          node.children.all? { |child| valid_body_arithmetic_expression?(@session.node_for(child), parameter_names) }
        else
          valid_parameter_forwarding_call?(node, parameter_names)
        end
      else
        false
      end
    end

    # Forwarding calls are admitted only as the whole callback body. Nested
    # arithmetic operands stay within the smaller Var/Number/+ grammar.
    private def valid_body_arithmetic_expression?(node : SyntaxNode, parameter_names : Array(String)) : Bool
      case node.kind
      when .var?, .number_literal?
        node.children.empty? && (node.kind.number_literal? || parameter_names.includes?(node.name.to_s))
      when .call?
        node.call_form == CallForm::Operator && node.name == "+" && node.children.size == 2 &&
          node.children.all? { |child| valid_body_arithmetic_expression?(@session.node_for(child), parameter_names) }
      else
        false
      end
    end

    private def valid_parameter_forwarding_call?(node : SyntaxNode, parameter_names : Array(String)) : Bool
      name = node.name
      return false unless node.call_form == CallForm::ParenthesizedDirect && name && node.name_span
      return false unless !Lexer::KEYWORDS.includes?(name) && @layout.valid_identifier_spelling?(name, allow_suffix: false)

      arguments = node.children
      return false unless arguments.size == parameter_names.size

      arguments.each_with_index.all? do |ref, index|
        argument = @session.node_for(ref)
        argument.kind.var? && argument.children.empty? && argument.name == parameter_names[index]?
      end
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
