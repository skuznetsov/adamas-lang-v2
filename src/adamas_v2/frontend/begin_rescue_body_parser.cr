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
      validate_protected_expression_node!(expression)
      expression
    end

    # Validate an already parsed protected expression. The direct Begin-family
    # parser uses this after consuming the expression once and discovering a
    # rescue clause, preserving the existing rescue-only shape without parsing
    # the source a second time.
    def validate_protected_expression_node!(expression : NodeRef) : Nil
      node = @session.node_for(expression)
      if node.kind.unless? || node.kind.if? || node.kind.while?
        @session.unsupported(node.span, "protected control expression is admitted only as the measured Unless(Return) shape")
      end
      if contains_call_block_or_block?(expression)
        @session.unsupported(node.span, "protected expression cannot contain a nested call block")
      end
    end

    # The pre-existing rescue slice admits one source-authenticated
    # Unless(Return) form through a dedicated parser route. Keep that exact
    # exception when the direct Begin family hands an already parsed node to
    # the rescue suffix; all other control expressions use the ordinary
    # protected-expression guard above.
    def validate_rescue_protected_expression_node!(expression : NodeRef) : Nil
      node = @session.node_for(expression)
      if valid_measured_unless_return?(expression)
        if contains_call_block_or_block?(expression)
          @session.unsupported(node.span, "protected Unless(Return) cannot contain a nested call block")
        end
      else
        validate_protected_expression_node!(expression)
      end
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
        if_conditions,
        expression_continuation
      )
      node = @session.node_for(expression)
      unless valid_measured_unless_return?(expression)
        @session.unsupported(node.span, "protected Return is admitted only as the measured Unless(Return) shape")
      end
      if contains_call_block_or_block?(expression)
        @session.unsupported(node.span, "protected Unless(Return) cannot contain a nested call block")
      end
      expression
    end

    private def valid_measured_unless_return?(expression : NodeRef) : Bool
      node = @session.node_for(expression)
      return false unless node.kind.unless? && node.end_span.nil? && node.children.size == 3

      condition = @session.node_for(node.children[0])
      returned = @session.node_for(node.children[1])
      empty_else = @session.node_for(node.children[2])
      returned.kind.return? && empty_else.kind.nop? &&
        node.span.start_byte == returned.span.start_byte &&
        condition.span.start_byte > returned.span.start_byte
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
        reject_postfix,
        expression_continuation
      )
    end
  end
end
