module AdamasV2
  # Parses Yield as an ordinary expression atom. This slice admits a bare
  # keyword or adjacent parenthesized positional arguments; call-label and
  # block-argument syntax remain outside the represented Yield shape.
  private class YieldExpressionParser
    @session : ParseSession
    @parse_argument : Proc(StatementContext, ExpressionParseContext, NodeRef)

    def initialize(
      @session : ParseSession,
      @parse_argument : Proc(StatementContext, ExpressionParseContext, NodeRef),
    )
    end

    def parse(
      keyword : ParseToken,
      context : StatementContext,
      expression_context : ExpressionParseContext,
    ) : NodeRef
      unless keyword.kind.keyword? && keyword.value == "yield"
        @session.unsupported(keyword.span, "Yield requires its source keyword")
      end

      @session.consume_item
      opening = @session.current_item.as?(ParseToken)
      unless opening && opening.kind.left_paren? && opening.span.start_byte == keyword.span.end_byte
        if command_argument = command_argument_after?(keyword)
          @session.unsupported(
            command_argument.span,
            "command-form Yield arguments are outside the positional Yield slice"
          )
        end
        return @session.append(SyntaxNodeKind::Yield, keyword.span)
      end

      @session.consume_item
      children = [] of NodeRef
      closing = @session.with_nesting(opening.span, "yield arguments") do
        skip_argument_layout
        unless @session.current_token.try(&.kind.right_paren?)
          loop do
            token = @session.current_token
            if token && (token.kind.comma? || token.kind.right_paren?)
              @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected a positional yield argument")
            end
            if token && NamedCallArgumentParser.new(@session).named_argument_ahead?
              @session.unsupported(token.span, "named Yield arguments are outside the positional Yield slice")
            end

            argument_context = expression_context.fresh_expression_boundary
            if root = @session.current_item
              argument_context = argument_context.with_argument_root_byte(root.span.start_byte)
            end
            children << @parse_argument.call(context, argument_context)
            skip_argument_layout

            if separator = @session.current_token
              if separator.kind.comma?
                @session.consume_item
                skip_argument_layout
                break if @session.current_token.try(&.kind.right_paren?)
                next
              elsif separator.kind.right_paren?
                break
              else
                @session.unsupported(separator.span, "only positional parenthesized yield arguments are represented")
              end
            else
              item = @session.current_item
              if item
                @session.unsupported(item.span, "yield argument form is outside the positional SourceSpan slice")
              end
              @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close yield arguments")
            end
          end
        end

        token = @session.current_token
        unless token && token.kind.right_paren?
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close yield arguments")
        end
        @session.consume_item.as(ParseToken)
      end

      @session.append(
        SyntaxNodeKind::Yield,
        @session.source_span(keyword.span.start_byte, closing.span.end_byte),
        children: children,
        end_span: closing.span,
        header_span: keyword.span,
      )
    end

    private def skip_argument_layout : Nil
      loop do
        @session.skip_horizontal_and_comments
        item = @session.current_item
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.consume_item
      end
    end

    private def command_argument_after?(keyword : ParseToken) : ParseEvent?
      following = @session.current_item
      return nil unless following
      return nil unless following.span.start_byte > keyword.span.end_byte

      # Only a same-line horizontal gap introduces an unparenthesized command
      # argument here. Newlines/comments and postfix/infix continuations remain
      # with the shared expression parser.
      gap_end = SyntaxSourceLayout.new(@session.revision).skip_horizontal_only(
        keyword.span.end_byte,
        following.span.start_byte,
      )
      return nil unless gap_end == following.span.start_byte
      return following if following.is_a?(ParseStringOpen)

      token = following.as?(ParseToken)
      return nil unless token
      return nil if token.kind.keyword? && token.value.in?("if", "unless", "while", "until")

      # Operators touching their operand are parsed by Crystal as command
      # arguments here (for example `yield *values` or `yield -1`). Keep those
      # forms outside the positional Yield representation. With a gap after
      # the operator, the shared expression parser owns the infix continuation
      # (`yield * values`, `yield - 1`).
      if token.value.in?("+", "-", "*", "**", "&")
        operand = @session.peek_after_ignored(1)
        return token if operand && token.span.end_byte == operand.span.start_byte
      elsif token.kind.bang? || (token.kind.keyword? && token.value == "not")
        return token
      end

      starts_command_argument = case token.kind
                                when .identifier?, .underscore?, .constant?, .integer_literal?, .float_literal?, .string_literal?,
                                     .char_literal?, .instance_variable?, .class_variable?, .left_paren?,
                                     .left_brace?, .left_bracket?, .proc_arrow?
                                  true
                                when .keyword?
                                  token.value.in?("pointerof", "yield", "begin", "case", "true", "false", "self", "nil")
                                else
                                  false
                                end
      token if starts_command_argument
    end
  end
end
