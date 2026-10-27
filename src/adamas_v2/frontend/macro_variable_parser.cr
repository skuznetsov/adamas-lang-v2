module AdamasV2
  # Parses an indexed macro variable through the ordinary expression grammar.
  # The scanner frame supplies the exact host-brace boundary and is popped as
  # that closing token is consumed.
  private class MacroVariableParser
    @session : ParseSession
    @expressions : ExpressionParser

    def initialize(@session : ParseSession, @expressions : ExpressionParser)
    end

    def parse(variable : ParseMacroVariable, expression_context : ExpressionParseContext) : NodeRef
      @session.consume_item
      unless variable.indexed
        return @session.append(
          SyntaxNodeKind::MacroVar,
          variable.span,
          name: variable.name,
          name_span: variable.name_span
        )
      end

      open_byte = variable.span.end_byte.to_i32 - 1
      @session.push_macro_template_variable(open_byte)
      children = [] of NodeRef

      first = @session.raw_item_at(0)
      case first
      when ParseToken
        if first.kind.right_brace?
          closing = @session.consume_item.as(ParseToken)
          return build(variable, closing, children)
        end
        if first.kind.comma?
          @session.reject(first.span, ParseIssueCode::ExpectedExpression, "expected an index expression")
        end
      when ParseTrivia
        @session.reject(first.span, ParseIssueCode::ExpectedExpression, "macro variable indices cannot begin with whitespace")
      when nil
        @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an index expression")
      end

      loop do
        child = @expressions.parse(
          StatementContext::TopLevel,
          expression_parse_context: expression_context
        )
        children << child
        child_span = @session.span_for(child)

        delimiter = next_delimiter
        unless delimiter.kind.comma? || delimiter.kind.right_brace?
          @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, "expected ',' or '}' after macro variable index")
        end
        unless valid_trivia?(child_span.end_byte, delimiter.span.start_byte, allow_newlines: true)
          @session.reject(delimiter.span, ParseIssueCode::UnexpectedToken, "invalid trivia after macro variable index")
        end

        if delimiter.kind.right_brace?
          closing = @session.consume_item.as(ParseToken)
          return build(variable, closing, children)
        end

        comma = @session.consume_item.as(ParseToken)
        skip_horizontal_space
        next_item = @session.raw_item_at(0)
        case next_item
        when ParseToken
          if next_item.kind.right_brace?
            unless valid_trivia?(comma.span.end_byte, next_item.span.start_byte, allow_newlines: false)
              @session.reject(next_item.span, ParseIssueCode::UnexpectedToken, "invalid trivia after macro variable index comma")
            end
            closing = @session.consume_item.as(ParseToken)
            return build(variable, closing, children)
          end
          if next_item.kind.comma?
            @session.reject(next_item.span, ParseIssueCode::ExpectedExpression, "expected an index expression")
          end
        when ParseTrivia
          @session.reject(next_item.span, ParseIssueCode::ExpectedExpression, "expected an index expression after comma")
        when nil
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected an index expression after comma")
        end
      end
    end

    private def next_delimiter : ParseToken
      loop do
        item = @session.peek_after_ignored(0)
        case item
        when ParseTrivia
          if item.kind.newline?
            @session.consume_item
            next
          end
          @session.reject(item.span, ParseIssueCode::UnexpectedToken, "expected ',' or '}' after macro variable index")
        when ParseToken
          return item
        when nil
          @session.reject(@session.eof_span, ParseIssueCode::UnexpectedToken, "expected '}' after macro variable index")
        else
          @session.reject(item.span, ParseIssueCode::UnexpectedToken, "expected ',' or '}' after macro variable index")
        end
      end
    end

    private def skip_horizontal_space : Nil
      while item = @session.raw_item_at(0)
        trivia = item.as?(ParseTrivia)
        break unless trivia && trivia.kind.horizontal_space?
        @session.advance_raw(1)
      end
    end

    private def valid_trivia?(start_byte : Int64, end_byte : Int64, allow_newlines : Bool) : Bool
      return false if start_byte < 0 || end_byte < start_byte || end_byte > @session.revision.byte_size

      cursor = start_byte
      while cursor < end_byte
        byte = @session.revision.byte_at(cursor)
        if byte.in?(0x20_u8, 0x09_u8)
          cursor += 1
        elsif allow_newlines && byte == 0x0a_u8
          cursor += 1
        elsif allow_newlines && byte == 0x0d_u8 && cursor + 1 < end_byte &&
              @session.revision.byte_at(cursor + 1) == 0x0a_u8
          cursor += 2
        elsif allow_newlines && byte == 0x23_u8
          cursor += 1
          while cursor < end_byte && !@session.revision.byte_at(cursor).in?(0x0a_u8, 0x0d_u8)
            cursor += 1
          end
          return false if cursor >= end_byte || !@session.revision.byte_at(cursor).in?(0x0a_u8, 0x0d_u8)
        else
          return false
        end
      end
      true
    end

    private def build(
      variable : ParseMacroVariable,
      closing : ParseToken,
      children : Array(NodeRef),
    ) : NodeRef
      unless closing.kind.right_brace?
        @session.reject(closing.span, ParseIssueCode::UnexpectedToken, "expected '}' after macro variable indices")
      end
      @session.append(
        SyntaxNodeKind::MacroVar,
        @session.source_span(variable.span.start_byte, closing.span.end_byte),
        name: variable.name,
        name_span: variable.name_span,
        children: children,
        end_span: closing.span
      )
    end
  end
end
