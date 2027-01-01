module AdamasV2
  # Parses Yield as an ordinary expression atom. Positional arguments may be
  # parenthesized or use Crystal's same-line command form; labels and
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
      first_item = @session.expression_start_item(context)
      opening = first_item.as?(ParseToken)
      unless opening && opening.kind.left_paren? && opening.span.start_byte == keyword.span.end_byte
        if command_argument = command_argument_after?(keyword, first_item)
          return parse_command_arguments(keyword, context, expression_context, command_argument)
        end
        return @session.append(SyntaxNodeKind::Yield, keyword.span)
      end

      @session.consume_item
      children = [] of NodeRef
      closing = @session.with_nesting(opening.span, "yield arguments") do
        skip_argument_layout
        argument_start = @session.expression_start_item(context)
        unless argument_start.as?(ParseToken).try(&.kind.right_paren?)
          loop do
            token = argument_start.as?(ParseToken)
            if token && (token.kind.comma? || token.kind.right_paren?)
              @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected a positional yield argument")
            end
            if token && NamedCallArgumentParser.new(@session).named_argument_ahead?
              @session.unsupported(token.span, "named Yield arguments are outside the positional Yield slice")
            end

            refuse_out_argument!(token)

            argument_context = expression_context.fresh_expression_boundary
            if root = argument_start
              argument_context = argument_context.with_argument_root_byte(root.span.start_byte)
            end
            children << @parse_argument.call(context, argument_context)
            skip_argument_layout

            if separator = @session.current_token
              if separator.kind.comma?
                @session.consume_item
                skip_argument_layout
                argument_start = @session.expression_start_item(context)
                break if argument_start.as?(ParseToken).try(&.kind.right_paren?)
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

    private def refuse_out_argument!(token : ParseToken?) : Nil
      return unless token && OutArgumentParser.new(@session).marker_at_argument_start?

      @session.unsupported(token.span, "out Yield arguments are outside the positional Yield slice")
    end

    private def parse_command_arguments(
      keyword : ParseToken,
      context : StatementContext,
      expression_context : ExpressionParseContext,
      first : ParseEvent,
    ) : NodeRef
      layout = SyntaxSourceLayout.new(@session.revision)
      children = [] of NodeRef

      loop do
        @session.skip_horizontal_space
        item = @session.expression_start_item(context)
        unless item
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected a command Yield argument")
        end

        token = item.as?(ParseToken)
        if token && (token.kind.comma? || token.kind.semicolon?)
          @session.reject(token.span, ParseIssueCode::ExpectedExpression, "expected a positional command Yield argument")
        end
        if token && NamedCallArgumentParser.new(@session).named_argument_ahead?
          @session.unsupported(token.span, "named command Yield arguments are outside the positional Yield slice")
        end
        if token && token.value.in?("*", "**", "&")
          @session.unsupported(token.span, "splat and block command Yield arguments are outside the positional Yield slice")
        end

        refuse_out_argument!(token)

        # Inside a command call, leave a `do` that no argument owns in place so
        # that it can be refused below.
        argument_context = expression_context.with_argument_root_byte(item.span.start_byte)
        argument = @parse_argument.call(context, argument_context)
        children << argument

        # A newline before a comma ends the command form. A comma itself may
        # continue the argument list across lines, matching the ordinary
        # positional argument layout.
        @session.skip_horizontal_space
        separator = @session.current_item
        if separator.as?(ParseToken).try(&.kind.comma?)
          @session.consume_item
          skip_argument_layout
          next_item = @session.expression_start_item(context)
          unless next_item
            @session.reject(@session.eof_span, ParseIssueCode::ExpectedExpression, "expected a command Yield argument after ','")
          end
          if next_token = next_item.as?(ParseToken)
            if next_token.kind.comma? || next_token.kind.semicolon?
              @session.reject(next_token.span, ParseIssueCode::ExpectedExpression, "expected a command Yield argument after ','")
            end
          end
          next
        end
        break
      end

      if expression_context.defers_do_blocks? && (block = @session.current_item.as?(ParseToken)) &&
         block.kind.keyword? && block.value == "do"
        @session.unsupported(block.span, "a do block after a command Yield inside a command call is outside the Yield slice")
      end

      last = children.last || @session.unsupported(first.span, "command Yield requires a positional argument")
      final_node = @session.node_for(last)
      consumed_end = layout.expression_consumed_end(final_node) do |ref|
        @session.node_for(ref)
      end
      unless consumed_end && consumed_end >= final_node.span.end_byte
        @session.unsupported(final_node.span, "command Yield argument extent is outside the source slice")
      end

      @session.append(
        SyntaxNodeKind::Yield,
        @session.source_span(keyword.span.start_byte, consumed_end),
        children: children,
        header_span: keyword.span,
      )
    end

    private def skip_argument_layout : Nil
      loop do
        @session.skip_horizontal_and_comments
        item = @session.raw_item_at(0)
        break unless item.is_a?(ParseTrivia) && item.kind.newline?
        @session.consume_item
      end
    end

    private def command_argument_after?(keyword : ParseToken, following : ParseEvent?) : ParseEvent?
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
      return following if following.is_a?(ParseStringOpen) || following.is_a?(ParseRegexOpen)

      token = following.as?(ParseToken)
      return nil unless token
      return nil if token.kind.keyword? && token.value.in?("if", "unless", "while", "until")
      if token.kind.keyword? && token.value == "do"
        @session.reject(token.span, ParseIssueCode::UnexpectedToken, "a Yield cannot own a do block")
      end

      # Tight unary + and - are command arguments (for example `yield -1`),
      # while tight splat and block forms remain outside this representation.
      # With a gap after an operator, the shared expression parser owns the
      # infix continuation (`yield - 1`).
      if token.value.in?("+", "-", "*", "**", "&")
        operand = @session.peek_after_ignored(1)
        return token if operand && token.span.end_byte == operand.span.start_byte
      elsif token.kind.bang? || (token.kind.keyword? && token.value == "not")
        return token
      end

      starts_command_argument = case token.kind
                                when .identifier?, .underscore?, .constant?, .integer_literal?, .float_literal?, .string_literal?,
                                     .char_literal?, .instance_variable?, .class_variable?, .left_paren?,
                                     .left_bracket?, .proc_arrow?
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
