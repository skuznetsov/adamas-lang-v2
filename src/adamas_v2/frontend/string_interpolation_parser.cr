module AdamasV2
  # Parses interpolation expressions with the ordinary expression parser over
  # the same ParseSession. The string kernel owns only boundaries and text
  # decoding; this parser owns the one-expression rule and lossless pieces.
  private class StringInterpolationParser
    @session : ParseSession
    @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef)

    def initialize(@session : ParseSession, @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef))
    end

    def parse(context : StatementContext, expression_parse_context : ExpressionParseContext) : NodeRef
      opening = @session.current_item.as?(ParseStringOpen)
      unless opening
        item = @session.current_item
        @session.reject(item.try(&.span) || @session.eof_span, ParseIssueCode::ExpectedExpression, "expected a string expression")
      end
      command = @session.revision.byte_at(opening.span.start_byte) == 0x60_u8
      @session.consume_item

      pending_text = [] of Tuple(SourceSpan, String)
      pieces = [] of NodeRef
      plain_value = String::Builder.new
      interpolated = false

      while item = @session.current_item
        case item
        when ParseStringText
          @session.consume_item
          decoded = LexStringInterpolationKernel.decode_string_text(
            @session.revision,
            item.span,
            command ? 0x60_u8 : 0x22_u8,
          )
          unless decoded.complete? && decoded.value
            @session.unsupported(item.span, "string text contains an unsupported escape or source byte")
          end
          value = decoded.value.not_nil!
          plain_value << value
          if command || interpolated
            pieces << append_text(item.span, value)
          else
            pending_text << {item.span, value}
          end
        when ParseInterpolationOpen
          interpolation_open = item
          @session.consume_item
          unless interpolated
            pending_text.each do |span, value|
              pieces << append_text(span, value)
            end
            pending_text.clear
            interpolated = true
          end

          if current = skip_to_interpolated_value(context)
            if current.is_a?(ParseInterpolationClose)
              @session.reject(current.span, ParseIssueCode::ExpectedExpression, "expected an expression inside string interpolation")
            end
          else
            @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an expression inside string interpolation")
          end

          expression = @parse_expression.call(context, expression_parse_context.fresh_expression_boundary)
          skip_interpolation_newlines
          closing = @session.current_item.as?(ParseInterpolationClose)
          unless closing
            unexpected = @session.current_item
            if unexpected
              @session.unsupported(unexpected.span, "string interpolation must contain exactly one complete expression")
            else
              @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected '}' to close string interpolation")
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
        when ParseStringClose
          @session.consume_item
          span = @session.source_span(opening.span.start_byte, item.span.end_byte)
          if command
            return @session.append(SyntaxNodeKind::CommandLiteral, span, children: pieces)
          end
          if interpolated
            return @session.append(SyntaxNodeKind::InterpolatedString, span, children: pieces)
          end
          return @session.append(SyntaxNodeKind::StringLiteral, span, value: plain_value.to_s)
        else
          @session.unsupported(item.span, "string contains an unsupported or misplaced lexical event")
        end
      end

      @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected closing quote for string")
    end

    private def append_text(span : SourceSpan, value : String) : NodeRef
      @session.append(SyntaxNodeKind::StringInterpolationText, span, value: value)
    end

    # current_item already ignores horizontal space and complete comments;
    # consume only the remaining physical line breaks around the expression.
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
