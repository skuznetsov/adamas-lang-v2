require "set"

module AdamasV2
  # Owns receiver brace callbacks admitted in postfix If/Unless conditions.
  # Each callback attaches to its immediate Call operand before logical
  # conditions are folded; general CallWithBlock parsing stays on do/end.
  private class ReceiverBracePostfixControlParser
    CONDITION_SHAPE_MESSAGE = "postfix receiver brace callbacks must be the condition or logical operands"

    @session : ParseSession
    @parameters : BlockParameterParser
    @body_validator : ReceiverBracePostfixControlBodyValidator
    @condition_wrappers : Array(Array(NodeRef))

    def initialize(@session : ParseSession)
      @parameters = BlockParameterParser.new(@session)
      @body_validator = ReceiverBracePostfixControlBodyValidator.new
      @condition_wrappers = [] of Array(NodeRef)
    end

    def with_condition(&parse_condition : -> NodeRef) : NodeRef
      wrappers = [] of NodeRef
      @condition_wrappers << wrappers
      begin
        condition = parse_condition.call
        validate_condition_shape!(condition, wrappers)
        condition
      ensure
        @condition_wrappers.pop
      end
    end

    def attach(
      expression : NodeRef,
      context : StatementContext,
      allow_call_block : Bool,
      &parse_body : StatementContext -> NodeRef
    ) : NodeRef
      @session.skip_horizontal_and_comments
      opening = @session.current_token
      return expression unless opening && opening.kind.left_brace?

      if !context.method_body? || !allow_call_block || @session.in_call_block_scope?
        @session.unsupported(opening.span, "postfix receiver brace condition is outside the direct nominal method statement corridor")
      end

      call = @session.node_for(expression)
      unless direct_receiver_call?(call)
        @session.unsupported(opening.span, "postfix brace condition requires a direct receiver Call")
      end

      call_span = @session.span_for(expression)
      layout = SyntaxSourceLayout.new(@session.revision)
      unless layout.skip_horizontal_only(call_span.end_byte, opening.span.start_byte) == opening.span.start_byte
        @session.unsupported(opening.span, "postfix brace condition requires a same-line receiver Call")
      end

      parse_brace_condition(expression, call_span.start_byte, opening, context) do |body_context|
        parse_body.call(body_context)
      end
    end

    private def parse_brace_condition(
      call_ref : NodeRef,
      call_start_byte : Int64,
      opening : ParseToken,
      context : StatementContext,
      &parse_body : StatementContext -> NodeRef
    ) : NodeRef
      @session.consume_item
      @session.with_nesting(opening.span, "postfix receiver brace condition") do
        parameter_metadata, header_span = @parameters.parse_after_brace
        unless parameter_metadata.size == 1 && !parameter_metadata[0].tuple? && header_span
          @session.unsupported(opening.span, "postfix brace condition requires one simple identifier parameter")
        end

        body, ending = @session.with_call_block_binding_scope(parameter_metadata) do
          @session.skip_horizontal_and_comments
          if @session.current_item.as?(ParseTrivia).try(&.kind.newline?)
            @session.unsupported(@session.current_item.not_nil!.span, "postfix brace condition body must stay on one line")
          end

          parsed_body = parse_body.call(context)
          body_node = @session.node_for(parsed_body)
          if @body_validator.contains_nested_block_or_callback?(body_node, @session.nodes_snapshot)
            @session.unsupported(@session.span_for(parsed_body), "postfix brace condition body cannot contain a nested callback")
          end
          unless @body_validator.valid?(body_node)
            @session.unsupported(@session.span_for(parsed_body), "postfix brace condition body must be one ordinary expression")
          end

          @session.skip_horizontal_and_comments
          closing = @session.current_token
          unless closing && closing.kind.right_brace?
            span = @session.current_item.try(&.span) || @session.eof_span
            @session.unsupported(span, "postfix brace condition requires its source-owned '}'")
          end
          unless SyntaxSourceLayout.new(@session.revision).line_terminator_free?(opening.span.start_byte, closing.span.end_byte)
            @session.unsupported(closing.span, "postfix brace condition header and body must stay on one line")
          end
          @session.consume_item
          {parsed_body, closing}
        end

        block = @session.append(
          SyntaxNodeKind::Block,
          @session.source_span(opening.span.start_byte, ending.span.end_byte),
          children: [body],
          end_span: ending.span,
          block_parameters: parameter_metadata,
          header_span: header_span
        )
        wrapper = @session.append(
          SyntaxNodeKind::CallWithBlock,
          @session.source_span(call_start_byte, ending.span.end_byte),
          children: [call_ref, block]
        )
        condition_wrappers = @condition_wrappers.last?
        unless condition_wrappers
          @session.unsupported(opening.span, "postfix receiver brace callback is outside its condition parse")
        end
        condition_wrappers << wrapper
        wrapper
      end
    end

    private def validate_condition_shape!(condition : NodeRef, wrappers : Array(NodeRef)) : Nil
      return if wrappers.empty?

      wrapper_members = Set(NodeRef).new(wrappers)
      visited = Set(NodeRef).new
      pending = [{condition, true}] of Tuple(NodeRef, Bool)

      until pending.empty?
        reference, logical_path = pending.pop
        next if visited.includes?(reference)
        visited << reference

        if wrapper_members.includes?(reference)
          unless logical_path
            @session.unsupported(@session.span_for(reference), CONDITION_SHAPE_MESSAGE)
          end
          next
        end

        node = @session.node_for(reference)
        child_logical_path = logical_path && (node.kind.and? || node.kind.or?)
        node.children.reverse_each do |child|
          pending << {child, child_logical_path}
        end
      end

      wrappers.each do |wrapper|
        unless visited.includes?(wrapper)
          @session.unsupported(@session.span_for(wrapper), CONDITION_SHAPE_MESSAGE)
        end
      end
    end

    private def direct_receiver_call?(node : SyntaxNode) : Bool
      node.kind.call? && node.call_form == CallForm::Receiver && node.children.size == 1
    end
  end
end
