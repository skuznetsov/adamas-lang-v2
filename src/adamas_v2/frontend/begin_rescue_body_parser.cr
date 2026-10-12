module AdamasV2
  # Owns the bounded Begin/rescue body continuations, leaving ParserRun focused
  # on entry selection and ordinary expression/statement dispatch.
  private class BeginRescueBodyParser
    @session : ParseSession
    @control_flow : ControlFlowParser

    def initialize(
      @session : ParseSession,
      @control_flow : ControlFlowParser,
    )
    end

    def parse_protected_expression(context : StatementContext, ordinary_expression : ExpressionContinuation) : NodeRef
      expression = ordinary_expression.call(context)
      node = @session.node_for(expression)
      if node.kind.unless? || node.kind.if? || node.kind.while?
        @session.unsupported(node.span, "protected control expression is admitted only as the measured Unless(Return) shape")
      end
      if contains_call_block_or_block?(expression)
        @session.unsupported(node.span, "protected expression cannot contain a nested call block")
      end
      expression
    end

    def parse_protected_return(
      token : ParseToken,
      context : StatementContext,
      expression_continuation : ExpressionContinuation,
      control_body_statements : StatementContinuation,
      unless_postfix_conditions : ExpressionContinuation,
      if_conditions : ExpressionContinuation,
    ) : NodeRef
      expression = @control_flow.parse_statement(
        token,
        context,
        StatementSlot::Disabled,
        expression_continuation,
        control_body_statements,
        unless_postfix_conditions,
        if_conditions
      )
      node = @session.node_for(expression)
      children = node.children.map { |child| @session.node_for(child) }
      valid_unless_return = node.kind.unless? && node.end_span.nil? && children.size == 3 &&
                            children[1].kind.return? && children[2].kind.nop? &&
                            node.span.start_byte == children[1].span.start_byte &&
                            children[0].span.start_byte > children[1].span.start_byte
      unless valid_unless_return
        @session.unsupported(node.span, "protected Return is admitted only as the measured Unless(Return) shape")
      end
      if contains_call_block_or_block?(expression)
        @session.unsupported(node.span, "protected Unless(Return) cannot contain a nested call block")
      end
      expression
    end

    private def contains_call_block_or_block?(root : NodeRef) : Bool
      pending = [root]
      while reference = pending.pop?
        node = @session.node_for(reference)
        return true if node.kind.in?(SyntaxNodeKind::CallWithBlock, SyntaxNodeKind::Block)

        pending.concat(node.children)
      end
      false
    end

    def parse_rescue_return(
      keyword : ParseToken,
      expression_continuation : ExpressionContinuation,
      control_body_statements : StatementContinuation,
    ) : NodeRef
      reject_postfix = ->(_context : StatementContext) do
        token = @session.current_token
        @session.unsupported(token ? token.span : @session.eof_span, "postfix control is outside a rescue Return body")
      end
      @control_flow.parse_statement(
        keyword,
        StatementContext::MethodBody,
        StatementSlot::Disabled,
        expression_continuation,
        control_body_statements,
        reject_postfix,
        reject_postfix
      )
    end
  end
end
