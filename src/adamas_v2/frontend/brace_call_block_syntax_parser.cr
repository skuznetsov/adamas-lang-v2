module AdamasV2
  # Parses one ordinary postfix brace block and assembles the existing
  # Block + CallWithBlock nodes. Immutable publication authenticates its
  # source geometry and statement owner.
  private class BraceCallBlockSyntaxParser
    @session : ParseSession
    @block_parameter_parser : BlockParameterParser

    def initialize(@session : ParseSession, @block_parameter_parser : BlockParameterParser)
    end

    def parse(
      call_ref : NodeRef,
      opening : ParseToken,
      context : StatementContext,
      statements : StatementContinuation,
    ) : NodeRef
      @session.consume_item
      @session.with_nesting(opening.span, "brace CallWithBlock") do
        parameters, header_span = @block_parameter_parser.parse_after_brace
        body_refs, ending = @session.with_call_block_binding_scope(parameters, opening.span.start_byte) do
          @session.with_loop_transfer_callback_scope do
            body_parser = StatementBodyParser.new(@session)
            body_parser.consume_opening_separators(context)
            body_refs = body_parser.parse_until_right_brace(
              statements,
              "brace call block",
              context,
              StatementSlot::CallBlockBody
            )
            closing = @session.current_token
            unless closing && closing.kind.right_brace?
              span = @session.current_item.try(&.span) || @session.eof_span
              @session.reject(span, ParseIssueCode::UnexpectedToken, "expected '}' to close brace call block")
            end
            @session.consume_item
            {body_refs, closing}
          end
        end

        block = @session.append(
          SyntaxNodeKind::Block,
          @session.source_span(opening.span.start_byte, ending.span.end_byte),
          children: body_refs,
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
