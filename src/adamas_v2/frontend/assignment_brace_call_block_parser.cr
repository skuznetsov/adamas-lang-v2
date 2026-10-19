module AdamasV2
  # Owns only the assignment-root brace CallWithBlock corridor. ExpressionParser
  # supplies the ordinary body-expression parser as a callback.
  private class AssignmentBraceCallBlockParser
    @session : ParseSession
    @syntax_parser : BraceCallBlockSyntaxParser

    def initialize(@session : ParseSession, block_parameter_parser : BlockParameterParser)
      @syntax_parser = BraceCallBlockSyntaxParser.new(@session, block_parameter_parser)
    end

    def attach(
      expression : NodeRef,
      context : StatementContext,
      grant : CallBlockBodyAssignmentBraceGrant,
      &parse_body : StatementContext -> NodeRef
    ) : NodeRef
      # Parser scopes the curly-token overlay around this granted assignment's
      # complete RHS, so nested scan decisions can see the same brace token.
      attach_with_brace_tokens(expression, context, grant) { |body_context| parse_body.call(body_context) }
    end

    private def attach_with_brace_tokens(
      expression : NodeRef,
      context : StatementContext,
      grant : CallBlockBodyAssignmentBraceGrant,
      &parse_body : StatementContext -> NodeRef
    ) : NodeRef
      @session.skip_horizontal_and_comments
      opening = @session.current_token
      return expression unless opening && opening.kind.left_brace?

      call_span = @session.span_for(expression)
      layout = SyntaxSourceLayout.new(@session.revision)
      unless layout.skip_horizontal_only(call_span.end_byte, opening.span.start_byte) == opening.span.start_byte
        @session.unsupported(opening.span, "brace call block must follow its ParenthesizedDirect call on the same line")
      end

      enclosing_block_start = @session.current_call_block_body_opening_start?
      unless @session.parenthesized_direct_call_with_one_argument?(expression) && enclosing_block_start &&
             grant.claim!(@session.span_for(expression).start_byte, enclosing_block_start)
        @session.unsupported(opening.span, "brace call block requires the assigned ParenthesizedDirect RHS in its original CallBlockBody statement")
      end

      @syntax_parser.parse(expression, opening, context, BraceCallBlockSyntaxRoute::AssignmentRhs) do |body_context|
        body = parse_body.call(body_context)
        unless @session.call_expression?(body)
          @session.unsupported(@session.span_for(body), "brace call block body must be one Call expression")
        end
        body
      end
    end
  end
end
