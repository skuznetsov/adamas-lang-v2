module AdamasV2
  # typeof is an expression-list atom in both value and type grammar. Its
  # operands reuse the caller's ordinary expression parser and binding context.
  private class TypeOfParser
    @session : ParseSession
    @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef)

    def initialize(
      @session : ParseSession,
      @parse_expression : Proc(StatementContext, ExpressionParseContext, NodeRef),
    )
    end

    def parse(
      keyword : ParseToken,
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : NodeRef
      unless keyword.kind.keyword? && keyword.value == "typeof"
        @session.reject(keyword.span, ParseIssueCode::UnexpectedToken, "expected typeof")
      end

      @session.with_nesting(keyword.span, "typeof") do
        @session.consume_item
        @session.skip_horizontal_and_comments
        opening = @session.current_token
        unless opening && opening.kind.left_paren?
          item = @session.current_item
          @session.reject(item ? item.span : @session.eof_span, ParseIssueCode::ExpectedRightParen, "expected '(' after typeof")
        end
        @session.consume_item

        parsed_operands = @session.with_typeof_binding_scope do
          @session.with_scan_decision(LexScanDecision::Legacy) do
            parse_operands(context, expression_parse_context)
          end
        end
        operands = parsed_operands[0]
        closing = parsed_operands[1]

        @session.append(
          SyntaxNodeKind::TypeOf,
          @session.source_span(keyword.span.start_byte, closing.span.end_byte),
          children: operands
        )
      end
    end

    private def parse_operands(
      context : StatementContext,
      expression_parse_context : ExpressionParseContext,
    ) : Tuple(Array(NodeRef), ParseToken)
      operands = [] of NodeRef
      skip_operand_trivia

      loop do
        if item = @session.current_item
          if token = item.as?(ParseToken)
            if token.kind.right_paren?
              @session.reject(token.span, ParseIssueCode::ExpectedExpression, "typeof requires at least one operand")
            end
          end
        end

        operands << @parse_expression.call(context, expression_parse_context.fresh_expression_boundary)
        had_newline = skip_operand_trivia
        separator = @session.current_token
        unless separator
          @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close typeof")
        end

        if separator.kind.right_paren?
          @session.consume_item
          return {operands, separator}
        elsif separator.kind.comma?
          if had_newline
            @session.reject(separator.span, ParseIssueCode::UnexpectedToken, "typeof operands must keep a comma on the same line as the preceding operand")
          end
          @session.consume_item
          skip_operand_trivia
          if closing = @session.current_token
            if closing.kind.right_paren?
              @session.consume_item
              return {operands, closing}
            end
          else
            @session.reject(@session.eof_span, ParseIssueCode::ExpectedRightParen, "expected ')' to close typeof")
          end
        else
          @session.refuse_further_argument!(separator)
          @session.reject(separator.span, ParseIssueCode::ExpectedRightParen, "expected ',' or ')' after typeof operand")
        end
      end
    end

    private def skip_operand_trivia : Bool
      had_newline = false
      while item = @session.current_item
        trivia = item.as?(ParseTrivia)
        break unless trivia
        had_newline ||= trivia.kind.newline?
        @session.consume_item
      end

      had_newline
    end
  end
end
