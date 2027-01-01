module AdamasV2
  # Parses a regex literal from the shared delimiter/interpolation event stream.
  # Pattern decoding stays separate from quoted-string decoding, and this
  # parser admits source structure without invoking a runtime regex engine.
  private class RegexLiteralParser
    @session : ParseSession
    @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef)

    def initialize(@session : ParseSession, @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef))
    end

    def parse(
      opening : ParseRegexOpen,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      pieces = [] of NodeRef

      while item = @session.current_item
        case item
        when ParseRegexText
          @session.consume_item
          decoded = LexStringInterpolationKernel.decode_regex_text(@session.revision, item.span)
          unless decoded.complete? && decoded.value
            @session.unsupported(item.span, "regex pattern contains an unsupported source byte")
          end
          value = decoded.value.not_nil!
          unless value.empty?
            pieces << @session.append(SyntaxNodeKind::StringInterpolationText, item.span, value: value)
          end
        when ParseInterpolationOpen
          interpolation_open = item
          @session.consume_item
          if current = skip_to_interpolated_value(context)
            if current.is_a?(ParseInterpolationClose)
              @session.reject(current.span, ParseIssueCode::ExpectedExpression, "expected an expression inside regex interpolation")
            end
          else
            @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an expression inside regex interpolation")
          end

          expression = @parse_expression.call(context, expression_parse_context.fresh_expression_boundary)
          skip_interpolation_newlines
          closing = @session.current_item.as?(ParseInterpolationClose)
          unless closing
            unexpected = @session.current_item
            if unexpected
              @session.unsupported(unexpected.span, "regex interpolation must contain exactly one complete expression")
            else
              @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected '}' to close regex interpolation")
            end
          end
          @session.consume_item
          pieces << @session.append(
            SyntaxNodeKind::StringInterpolationExpression,
            @session.source_span(interpolation_open.span.start_byte, closing.span.end_byte),
            children: [expression],
            end_span: closing.span,
            header_span: interpolation_open.span
          )
        when ParseRegexClose
          @session.consume_item
          span = @session.source_span(opening.span.start_byte, item.span.end_byte)
          return @session.append(
            SyntaxNodeKind::RegexLiteral,
            span,
            children: pieces,
            regex_options: item.options,
          )
        when ParseLexError
          @session.reject(item.span, ParseIssueCode::LexicalError, "unterminated regex literal")
        else
          @session.unsupported(item.span, "regex literal contains an unsupported or misplaced lexical event")
        end
      end

      @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected closing delimiter for regex literal")
    end

    # The value may itself be a regex, whose slash is not a division, so every
    # look at it has to be a look at the start of an expression.
    private def skip_to_interpolated_value(context : StatementContext) : ParseEvent?
      while item = @session.expression_start_item(context)
        return item unless item.as?(ParseTrivia).try(&.kind.newline?)
        @session.consume_item
      end
    end

    private def skip_interpolation_newlines : Nil
      while @session.current_item.as?(ParseTrivia).try(&.kind.newline?)
        @session.consume_item
      end
    end
  end
end
