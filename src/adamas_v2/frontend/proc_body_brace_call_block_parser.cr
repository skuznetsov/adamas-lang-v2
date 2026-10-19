module AdamasV2
  # Attaches the narrow brace CallWithBlock form admitted at a direct
  # ProcLiteralBody statement boundary. ExpressionParser remains authoritative
  # for both the call and its single body expression.
  private class ProcBodyBraceCallBlockParser
    OWNER_REFUSAL = "Proc-body brace CallWithBlock requires a direct statement or complete local assignment RHS"

    @session : ParseSession
    @layout : SyntaxSourceLayout
    @syntax_parser : BraceCallBlockSyntaxParser

    def initialize(@session : ParseSession, block_parameter_parser : BlockParameterParser)
      @layout = SyntaxSourceLayout.new(@session.revision)
      @syntax_parser = BraceCallBlockSyntaxParser.new(@session, block_parameter_parser)
    end

    def attach(
      expression : NodeRef,
      context : StatementContext,
      grant : ProcBodyBraceCallBlockGrant,
      &parse_body : StatementContext -> NodeRef
    ) : NodeRef
      @session.skip_horizontal_and_comments
      opening = @session.current_token
      return expression unless opening && opening.kind.left_brace?

      call = @session.node_for(expression)
      unless context.proc_body? && grant.claim!(@session.span_for(expression).start_byte) && valid_callee?(call)
        @session.unsupported(opening.span, OWNER_REFUSAL)
      end
      unless @layout.skip_horizontal_only(call.span.end_byte, opening.span.start_byte) == opening.span.start_byte
        @session.unsupported(opening.span, "Proc-body brace CallWithBlock must follow its callee on the same line")
      end

      @syntax_parser.parse(expression, opening, context, BraceCallBlockSyntaxRoute::ProcBody) do |body_context|
        parse_body.call(body_context)
      end
    end

    private def valid_callee?(call : SyntaxNode) : Bool
      form = call.call_form
      return false unless call.kind.call? && form && form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
      return false if call.children.empty?

      # Child zero is the receiver. Named arguments own distinct syntax nodes;
      # spread/splat argument forms are rejected by the shared argument parser.
      call.children.skip(1).none? do |argument_ref|
        @session.node_for(argument_ref).kind.named_argument?
      end
    end
  end
end
