module AdamasV2
  # Owns the existing typed function header and node assembly. The explicit
  # statement context preserves its top-level-only admission; ParserRun supplies
  # the recursive body parser through the same ParseSession.
  private class FunctionDefinitionParser
    @session : ParseSession
    @expressions : ExpressionParser
    @parse_body : Proc(Tuple(NodeRef?, ParseToken))

    def initialize(
      @session : ParseSession,
      @expressions : ExpressionParser,
      @parse_body : Proc(Tuple(NodeRef?, ParseToken)),
    )
    end

    def parse(open : ParseToken, context : StatementContext) : NodeRef
      @session.with_definition_scope do
        parse_definition(open, context)
      end
    end

    private def parse_definition(open : ParseToken, context : StatementContext) : NodeRef
      unless context.top_level?
        @session.unsupported(open.span, "nested function definition is outside the parser slice")
      end
      @session.consume_item
      name = @session.current_item.as?(ParseToken)
      unless name
        @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected a function name after 'def'")
      end
      unless name.kind.identifier?
        @session.unsupported(name.span, "function name form is outside the parser slice")
      end
      if name.value.ends_with?('?') || name.value.ends_with?('!')
        @session.unsupported(name.span, "punctuated function names are outside the parser slice")
      end
      @session.consume_item
      @session.skip_horizontal_and_comments

      opening = @session.current_item.as?(ParseToken)
      unless opening
        if @session.current_item.nil?
          @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected a parenthesized function signature")
        end
        @session.unsupported(@session.current_item.not_nil!.span, "function signature form is outside the parser slice")
      end
      @session.unsupported(opening.span, "function signature form is outside the parser slice") unless opening.kind.left_paren?
      @session.consume_item

      parameters = [] of NodeRef
      parameter_names = Set(String).new
      skip_signature_trivia
      unless @session.current_item.as?(ParseToken).try(&.kind.right_paren?)
        loop do
          parameter_name = @session.current_item.as?(ParseToken)
          unless parameter_name
            if @session.current_item.nil?
              @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected a function parameter or ')'")
            end
            @session.unsupported(@session.current_item.not_nil!.span, "function parameter form is outside the parser slice")
          end
          unless parameter_name.kind.identifier? && !parameter_name.value.ends_with?('?') && !parameter_name.value.ends_with?('!')
            @session.unsupported(parameter_name.span, "function parameter form is outside the parser slice")
          end
          if parameter_names.includes?(parameter_name.value)
            @session.reject(parameter_name.span, ParseIssueCode::UnexpectedToken, "duplicate function parameter name #{parameter_name.value}")
          end
          parameter_names << parameter_name.value
          @session.consume_item
          @session.skip_horizontal_and_comments
          colon = @session.with_scan_decision(LexScanDecision::TypeColon) do
            current = @session.current_item
            token = current.as?(ParseToken)
            unless token
              if current.nil?
                @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected ':' and a parameter type")
              end
              @session.unsupported(current.not_nil!.span, "untyped function parameters are outside the parser slice")
            end
            @session.unsupported(token.span, "expected ':' before parameter type") unless token.kind.colon?
            @session.consume_item
            token
          end
          skip_signature_trivia
          parameter_type = @expressions.parse_type("parameter")
          parameter_type_span = @session.span_for(parameter_type)
          parameter_span = @session.source_span(parameter_name.span.start_byte, parameter_type_span.end_byte)
          parameters << @session.append(
            SyntaxNodeKind::Parameter,
            parameter_span,
            name: parameter_name.value,
            children: [parameter_type],
            name_span: parameter_name.span
          )
          skip_signature_trivia
          item = @session.current_item
          case item
          when ParseToken
            if item.kind.comma?
              @session.consume_item
              skip_signature_trivia
              break if @session.current_item.as?(ParseToken).try(&.kind.right_paren?)
            elsif item.kind.right_paren?
              break
            else
              @session.reject(item.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after parameter")
            end
          when ParseTrivia
            @session.reject(item.span, ParseIssueCode::UnexpectedToken, "expected ',' or ')' after parameter")
          when nil
            @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected ')' after function parameters")
          else
            @session.unsupported(item.span, "function parameter list is outside the parser slice")
          end
        end
      end

      closing = @session.current_item.as?(ParseToken)
      @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected ')' after function parameters") unless closing
      @session.reject(closing.span, ParseIssueCode::UnexpectedToken, "expected ')' after function parameters") unless closing.kind.right_paren?
      @session.consume_item
      @session.skip_horizontal_and_comments
      return_colon = @session.with_scan_decision(LexScanDecision::TypeColon) do
        current = @session.current_item
        token = current.as?(ParseToken)
        unless token
          if current.nil?
            @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected a result type after function signature")
          end
          @session.unsupported(current.not_nil!.span, "inferred function return types are outside the parser slice")
        end
        @session.unsupported(token.span, "expected ':' before function result type") unless token.kind.colon?
        @session.consume_item
        token
      end
      skip_signature_trivia
      return_type = @expressions.parse_type("result")
      return_span = @session.span_for(return_type)
      signature_span = @session.source_span(opening.span.start_byte, return_span.end_byte)
      signature_children = parameters + [return_type]
      signature = @session.append(SyntaxNodeKind::FunctionSignature, signature_span, children: signature_children)

      @session.with_bindings(parameter_names) do
        consume_function_body_separator
        body_expression, terminator = @parse_body.call
        body_span = if body_ref = body_expression
                      @session.span_for(body_ref)
                    else
                      @session.source_span(terminator.span.start_byte, terminator.span.start_byte)
                    end
        body_children = body_expression ? [body_expression.not_nil!] : [] of NodeRef
        function_body = @session.append(SyntaxNodeKind::FunctionBody, body_span, children: body_children)
        definition_span = @session.source_span(open.span.start_byte, terminator.span.end_byte)
        @session.append(
          SyntaxNodeKind::FunctionDef,
          definition_span,
          name: name.value,
          children: [signature, function_body],
          name_span: name.span
        )
      end
    end

    private def skip_signature_trivia : Nil
      loop do
        item = @session.raw_item_at(0)
        if item.is_a?(ParseTrivia) && (item.kind.horizontal_space? || item.kind.comment? || item.kind.newline?)
          @session.advance_raw(1)
        else
          break
        end
      end
    end

    private def consume_function_body_separator : Nil
      loop do
        item = @session.current_item
        case item
        when ParseTrivia
          if item.kind.newline?
            @session.consume_item
          else
            break
          end
        when ParseToken
          if item.kind.semicolon?
            @session.consume_item
          else
            break
          end
        else
          break
        end
        @session.skip_horizontal_and_comments
      end
    end
  end
end
