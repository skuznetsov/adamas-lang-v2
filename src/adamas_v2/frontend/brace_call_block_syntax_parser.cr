module AdamasV2
  # Selects mechanics and diagnostics only. Callers retain authorization,
  # callee shape, token overlays, and owner policy.
  private enum BraceCallBlockSyntaxRoute
    ProcBody
    AssignmentRhs
    MethodBody

    def requires_nonempty_body? : Bool
      self == ProcBody || self == MethodBody
    end

    def requires_horizontal_body_close? : Bool
      self == ProcBody || self == MethodBody
    end
  end

  # Parses the shared brace/header/body/close shape and assembles the existing
  # Block + CallWithBlock nodes after a caller has admitted the route.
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
      route : BraceCallBlockSyntaxRoute,
      &parse_body : StatementContext -> NodeRef
    ) : NodeRef
      @session.consume_item
      @session.with_nesting(opening.span, nesting_name(route)) do
        parameters, header_span = @block_parameter_parser.parse_after_brace
        unless parameters.size == 1 && header_span
          @session.unsupported(opening.span, parameter_refusal(route))
        end

        body_opening = route.in?(BraceCallBlockSyntaxRoute::ProcBody, BraceCallBlockSyntaxRoute::MethodBody) ? opening.span.start_byte : nil
        body, ending = @session.with_call_block_binding_scope(parameters, body_opening) do
          @session.skip_horizontal_and_comments
          if @session.current_item.as?(ParseTrivia).try(&.kind.newline?)
            @session.unsupported(@session.current_item.not_nil!.span, body_line_refusal(route))
          end
          if route.requires_nonempty_body?
            if closing = @session.current_token
              if closing.kind.right_brace?
                @session.unsupported(closing.span, empty_body_refusal(route))
              end
            end
          end

          body = parse_body.call(context)
          body_node = @session.node_for(body)

          @session.skip_horizontal_and_comments
          closing = @session.current_token
          unless closing && closing.kind.right_brace?
            span = @session.current_item.try(&.span) || @session.eof_span
            @session.unsupported(span, close_refusal(route))
          end
          unless @layout.line_terminator_free?(opening.span.start_byte, closing.span.end_byte)
            @session.unsupported(closing.span, block_line_refusal(route))
          end
          if route.requires_horizontal_body_close?
            unless @layout.skip_horizontal_only(body_node.span.end_byte, closing.span.start_byte) == closing.span.start_byte
              @session.unsupported(closing.span, body_close_refusal(route))
            end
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

    private def nesting_name(route : BraceCallBlockSyntaxRoute) : String
      case route
      when .proc_body?
        "Proc-body brace CallWithBlock"
      when .assignment_rhs?
        "brace call block"
      when .method_body?
        "MethodBody brace CallWithBlock"
      else
        raise "unknown brace CallWithBlock syntax route"
      end
    end

    private def parameter_refusal(route : BraceCallBlockSyntaxRoute) : String
      case route
      when .proc_body?
        "Proc-body brace CallWithBlock requires one simple pipe parameter"
      when .assignment_rhs?
        "brace call block requires one simple identifier parameter"
      when .method_body?
        "MethodBody brace CallWithBlock requires one simple pipe parameter"
      else
        raise "unknown brace CallWithBlock syntax route"
      end
    end

    private def body_line_refusal(route : BraceCallBlockSyntaxRoute) : String
      case route
      when .proc_body?
        "Proc-body brace CallWithBlock must stay on one line"
      when .assignment_rhs?
        "brace call block body must stay on one line"
      when .method_body?
        "MethodBody brace CallWithBlock must stay on one line"
      else
        raise "unknown brace CallWithBlock syntax route"
      end
    end

    private def empty_body_refusal(route : BraceCallBlockSyntaxRoute) : String
      case route
      when .proc_body?
        "Proc-body brace CallWithBlock requires one admitted expression"
      when .assignment_rhs?
        "brace call block requires one admitted expression"
      when .method_body?
        "MethodBody brace CallWithBlock requires one admitted expression"
      else
        raise "unknown brace CallWithBlock syntax route"
      end
    end

    private def close_refusal(route : BraceCallBlockSyntaxRoute) : String
      case route
      when .proc_body?
        "Proc-body brace CallWithBlock requires its source-owned '}'"
      when .assignment_rhs?
        "brace call block requires its source-owned '}'"
      when .method_body?
        "MethodBody brace CallWithBlock requires its source-owned '}'"
      else
        raise "unknown brace CallWithBlock syntax route"
      end
    end

    private def block_line_refusal(route : BraceCallBlockSyntaxRoute) : String
      case route
      when .proc_body?
        "Proc-body brace CallWithBlock header and body must stay on one line"
      when .assignment_rhs?
        "brace call block header and body must stay on one line"
      when .method_body?
        "MethodBody brace CallWithBlock header and body must stay on one line"
      else
        raise "unknown brace CallWithBlock syntax route"
      end
    end

    private def body_close_refusal(route : BraceCallBlockSyntaxRoute) : String
      case route
      when .proc_body?
        "Proc-body brace CallWithBlock body must end before its closing brace"
      when .assignment_rhs?
        ""
      when .method_body?
        "MethodBody brace CallWithBlock body must end before its closing brace"
      else
        raise "unknown brace CallWithBlock syntax route"
      end
    end
  end
end
