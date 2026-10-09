module AdamasV2
  # Owns only the assignment-root brace CallWithBlock corridor. ExpressionParser
  # supplies the ordinary body-expression parser as a callback.
  private class AssignmentBraceCallBlockParser
    @session : ParseSession
    @block_parameter_parser : BlockParameterParser

    def initialize(@session : ParseSession, @block_parameter_parser : BlockParameterParser)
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

      parse_brace_call_block(expression, opening, context) { |body_context| parse_body.call(body_context) }
    end

    private def parse_brace_call_block(call_ref : NodeRef, opening : ParseToken, context : StatementContext, &parse_body : StatementContext -> NodeRef) : NodeRef
      @session.consume_item
      @session.with_nesting(opening.span, "brace call block") do
        parameters, header_span = @block_parameter_parser.parse_after_brace
        unless parameters.size == 1 && header_span
          @session.unsupported(opening.span, "brace call block requires one simple identifier parameter")
        end

        body, ending = @session.with_call_block_binding_scope(parameters) do
          @session.skip_horizontal_and_comments
          if @session.current_item.as?(ParseTrivia).try(&.kind.newline?)
            @session.unsupported(@session.current_item.not_nil!.span, "brace call block body must stay on one line")
          end
          body = parse_body.call(context)
          unless @session.call_expression?(body)
            @session.unsupported(@session.span_for(body), "brace call block body must be one Call expression")
          end
          @session.skip_horizontal_and_comments
          closing = @session.current_token
          unless closing && closing.kind.right_brace?
            span = @session.current_item.try(&.span) || @session.eof_span
            @session.unsupported(span, "brace call block requires its source-owned '}'")
          end
          unless SyntaxSourceLayout.new(@session.revision).line_terminator_free?(opening.span.start_byte, closing.span.end_byte)
            @session.unsupported(closing.span, "brace call block header and body must stay on one line")
          end
          @session.consume_item
          {body, closing}
        end

        block = @session.append(
          SyntaxNodeKind::Block,
          @session.source_span(opening.span.start_byte, ending.span.end_byte),
          children: [body],
          end_span: ending.span,
          block_parameters: parameters,
          header_span: header_span
        )
        call_span = @session.span_for(call_ref)
        @session.append(
          SyntaxNodeKind::CallWithBlock,
          @session.source_span(call_span.start_byte, ending.span.end_byte),
          children: [call_ref, block]
        )
      end
    end
  end
end
