module AdamasV2
  # Attaches the narrow brace CallWithBlock form admitted at a direct
  # ProcLiteralBody statement boundary. ExpressionParser remains authoritative
  # for both the call and its single body expression.
  private class ProcBodyBraceCallBlockParser
    OWNER_REFUSAL = "Proc-body brace CallWithBlock requires a direct statement or complete local assignment RHS"

    @session : ParseSession
    @block_parameter_parser : BlockParameterParser
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession, @block_parameter_parser : BlockParameterParser)
      @layout = SyntaxSourceLayout.new(@session.revision)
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

      parse_brace_call_block(expression, opening, context) { |body_context| parse_body.call(body_context) }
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

    private def parse_brace_call_block(
      call_ref : NodeRef,
      opening : ParseToken,
      context : StatementContext,
      &parse_body : StatementContext -> NodeRef
    ) : NodeRef
      @session.consume_item
      @session.with_nesting(opening.span, "Proc-body brace CallWithBlock") do
        parameters, header_span = @block_parameter_parser.parse_after_brace
        unless parameters.size == 1 && header_span
          @session.unsupported(opening.span, "Proc-body brace CallWithBlock requires one simple pipe parameter")
        end

        body, ending = @session.with_call_block_binding_scope(parameters, opening.span.start_byte) do
          @session.skip_horizontal_and_comments
          if @session.current_item.as?(ParseTrivia).try(&.kind.newline?)
            @session.unsupported(@session.current_item.not_nil!.span, "Proc-body brace CallWithBlock must stay on one line")
          end
          if closing = @session.current_token
            if closing.kind.right_brace?
              @session.unsupported(closing.span, "Proc-body brace CallWithBlock requires one admitted expression")
            end
          end

          body = parse_body.call(context)
          body_node = @session.node_for(body)

          @session.skip_horizontal_and_comments
          closing = @session.current_token
          unless closing && closing.kind.right_brace?
            span = @session.current_item.try(&.span) || @session.eof_span
            @session.unsupported(span, "Proc-body brace CallWithBlock requires its source-owned '}'")
          end
          unless @layout.line_terminator_free?(opening.span.start_byte, closing.span.end_byte)
            @session.unsupported(closing.span, "Proc-body brace CallWithBlock header and body must stay on one line")
          end
          unless @layout.skip_horizontal_only(body_node.span.end_byte, closing.span.start_byte) == closing.span.start_byte
            @session.unsupported(closing.span, "Proc-body brace CallWithBlock body must end before its closing brace")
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
