module AdamasV2
  # Shared postfix if/unless construction for statement-owned expressions and
  # explicit parenthesized expression boundaries.
  private class PostfixControlParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse(
      expression : NodeRef,
      context : StatementContext,
      condition_expression : ExpressionContinuation,
    ) : NodeRef
      keyword = @session.current_token
      return expression unless keyword && keyword.kind.keyword? && keyword.value.in?("if", "unless")
      if @session.node_for(expression).kind.multi_assign?
        @session.unsupported(keyword.span, "postfix control on MultiAssign is outside the admitted statement-owner slice")
      end

      @session.consume_item
      condition = condition_expression.call(context)
      expression_span = @session.span_for(expression)
      condition_span = @session.span_for(condition)
      nop = @session.append(SyntaxNodeKind::Nop, @session.source_span(condition_span.end_byte, condition_span.end_byte))
      kind = keyword.value == "unless" ? SyntaxNodeKind::Unless : SyntaxNodeKind::If
      @session.append(
        kind,
        @session.source_span(expression_span.start_byte, condition_span.end_byte),
        children: [condition, expression, nop]
      )
    end
  end
end
