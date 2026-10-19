module AdamasV2
  # Attaches one brace CallWithBlock to the complete expression selected by a
  # direct nominal MethodBody statement. Shared delimiter mechanics remain in
  # BraceCallBlockSyntaxParser; this class owns only the route grant and callee.
  private class MethodBodyBraceCallBlockParser
    OWNER_REFUSAL = "MethodBody brace CallWithBlock requires a direct receiver call statement"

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
      grant : MethodBodyBraceCallBlockGrant,
      &parse_body : StatementContext -> NodeRef
    ) : NodeRef
      @session.skip_horizontal_and_comments
      opening = @session.current_token
      return expression unless opening && opening.kind.left_brace?

      call = @session.node_for(expression)
      unless context.method_body? && grant.claim!(@session.span_for(expression).start_byte) && valid_callee?(call)
        @session.unsupported(opening.span, OWNER_REFUSAL)
      end
      unless @layout.skip_horizontal_only(call.span.end_byte, opening.span.start_byte) == opening.span.start_byte
        @session.unsupported(opening.span, "MethodBody brace CallWithBlock must follow its callee on the same line")
      end

      @syntax_parser.parse(expression, opening, context, BraceCallBlockSyntaxRoute::MethodBody) do |body_context|
        parse_body.call(body_context)
      end
    end

    private def valid_callee?(call : SyntaxNode) : Bool
      form = call.call_form
      return false unless call.kind.call? && form && form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
      return false if call.children.empty?

      call.children.skip(1).none? do |argument_ref|
        @session.node_for(argument_ref).kind.named_argument?
      end
    end
  end
end
