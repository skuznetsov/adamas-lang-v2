module AdamasV2
  # Parses one ordinary postfix brace block and assembles the existing
  # Block + CallWithBlock nodes. Immutable publication authenticates its
  # source geometry and statement owner.
  private class BraceCallBlockSyntaxParser
    @session : ParseSession
    @block_parameter_parser : BlockParameterParser
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession, @block_parameter_parser : BlockParameterParser)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse(
      call_ref : NodeRef,
      opening : ParseToken,
      context : StatementContext,
      &parse_body : StatementContext -> NodeRef
    ) : NodeRef
      @session.consume_item
      @session.with_nesting(opening.span, "brace CallWithBlock") do
        parameters, header_span = @block_parameter_parser.parse_after_brace
        unless parameters.size == 1 && header_span
          @session.unsupported(opening.span, "brace CallWithBlock requires one simple pipe parameter")
        end

        body, ending = @session.with_call_block_binding_scope(parameters) do
          @session.skip_horizontal_and_comments
          if @session.current_item.as?(ParseTrivia).try(&.kind.newline?)
            @session.unsupported(@session.current_item.not_nil!.span, "brace CallWithBlock body must stay on one line")
          end
          if closing = @session.current_token
            if closing.kind.right_brace?
              @session.unsupported(closing.span, "brace CallWithBlock requires one admitted expression")
            end
          end

          body = parse_body.call(context)
          body_node = @session.node_for(body)

          @session.skip_horizontal_and_comments
          closing = @session.current_token
          unless closing && closing.kind.right_brace?
            span = @session.current_item.try(&.span) || @session.eof_span
            @session.unsupported(span, "brace CallWithBlock requires its source-owned '}'")
          end
          unless @layout.line_terminator_free?(opening.span.start_byte, closing.span.end_byte)
            @session.unsupported(closing.span, "brace CallWithBlock header and body must stay on one line")
          end
          unless @layout.skip_horizontal_only(body_node.span.end_byte, closing.span.start_byte) == closing.span.start_byte
            @session.unsupported(closing.span, "brace CallWithBlock body must end before its closing brace")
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
