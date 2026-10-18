module AdamasV2
  # Parses the measured exclusive-range index form without replacing the
  # ordinary expression parser. The delimiter is observed only in its scoped
  # scanner context; both endpoints still use the normal precedence parser.
  private class ExclusiveIndexRangeParser
    @session : ParseSession
    @layout : SyntaxSourceLayout

    def initialize(@session : ParseSession)
      @layout = SyntaxSourceLayout.new(@session.revision)
    end

    def parse_index(receiver : NodeRef, &parse_expression : -> NodeRef) : NodeRef
      return yield unless @session.exclusive_index_range_method_scope? &&
                          @session.node_for(receiver).kind.var?

      @session.with_exclusive_index_range_delimiter_tokens do
        parse_index_with_range_delimiter { yield }
      end
    end

    private def parse_index_with_range_delimiter(&parse_expression : -> NodeRef) : NodeRef
      lower_ref = yield
      lower = @session.node_for(lower_ref)
      delimiter = @session.current_token
      return lower_ref unless delimiter && delimiter.kind.exclusive_index_range_delimiter?

      lower_names = ExclusiveIndexRangeEndpointShape.variable_names(lower, ExclusiveIndexRangeEndpointRole::Lower, @layout) do |ref|
        @session.node_for(ref)
      end
      unless lower_names && lower_names.not_nil!.all? { |name| bound_variable?(name) }
        @session.unsupported(lower.span, "exclusive index range lower endpoint is outside the bound Var or Var + integer slice")
      end
      unless lower.span.end_byte == delimiter.span.start_byte && delimiter.value == "..."
        @session.unsupported(delimiter.span, "exclusive index range delimiter must immediately follow its lower endpoint")
      end

      @session.consume_item
      upper_ref = yield
      upper = @session.node_for(upper_ref)
      upper_names = ExclusiveIndexRangeEndpointShape.variable_names(upper, ExclusiveIndexRangeEndpointRole::Upper, @layout) do |ref|
        @session.node_for(ref)
      end
      unless upper_names && upper_names.not_nil!.all? { |name| bound_variable?(name) }
        @session.unsupported(upper.span, "exclusive index range upper endpoint is outside the bound Var or Var - integer slice")
      end
      unless delimiter.span.end_byte == upper.span.start_byte
        @session.unsupported(upper.span, "exclusive index range delimiter must immediately precede its upper endpoint")
      end

      @session.append(
        SyntaxNodeKind::RangeLiteral,
        @session.source_span(lower.span.start_byte, upper.span.end_byte),
        value: "...",
        children: [lower_ref, upper_ref]
      )
    end

    # Called at the completed statement boundary, after call-block attachment
    # and specialized assignment dispatch. It converts a recognized range in
    # any unadmitted expression owner into an ordinary Unsupported parse result
    # instead of allowing immutable-tree validation to fail on parser output.
    def validate_statement_root!(root : NodeRef) : Nil
      root_node = @session.node_for(root)
      if root_node.kind.tuple_literal?
        validate_direct_tuple_statement!(root_node)
      else
        validate_expression_node!(root, true, false)
      end
    end

    private def validate_direct_tuple_statement!(tuple : SyntaxNode) : Nil
      tuple.children.each do |member_ref|
        member = @session.node_for(member_ref)
        if ordinary_tuple_call?(member)
          validate_expression_node!(member_ref, true, false)
        else
          validate_expression_node!(member_ref, false, false)
        end
      end
    end

    private def validate_expression_node!(ref : NodeRef, argument_corridor : Bool, range_index_child : Bool) : Nil
      node = @session.node_for(ref)
      if node.kind.range_literal?
        unless range_index_child && argument_corridor
          @session.unsupported(node.span, "exclusive index range is outside the admitted IndexRead owner corridor")
        end
        return
      end

      children = node.children
      if node.kind.call? && node.call_form.try(&.index_read?) == true && children.size == 2
        receiver = @session.node_for(children[0])
        index = @session.node_for(children[1])
        if index.kind.range_literal?
          unless receiver.kind.var? && argument_corridor
            @session.unsupported(index.span, "exclusive index range requires an ordinary Var-receiver IndexRead in the method statement corridor")
          end
          validate_expression_node!(children[0], false, false)
          validate_expression_node!(children[1], true, true)
          return
        end
      end

      children.each_with_index do |child, slot|
        child_corridor = argument_corridor && ordinary_call_argument_slot?(node, slot)
        validate_expression_node!(child, child_corridor, false)
      end
    end

    private def ordinary_call_argument_slot?(node : SyntaxNode, slot : Int32) : Bool
      return false unless node.kind.call?

      case node.call_form
      when CallForm::ParenthesizedDirect
        slot >= 0
      when CallForm::ReceiverParenthesized
        slot >= 1
      when CallForm::ImplicitArguments
        slot == 0
      else
        false
      end
    end

    private def ordinary_tuple_call?(node : SyntaxNode) : Bool
      return false unless node.kind.call?

      node.call_form.try do |form|
        form.in?(CallForm::ParenthesizedDirect, CallForm::ReceiverParenthesized, CallForm::ImplicitArguments)
      end == true
    end

    private def bound_variable?(name : String) : Bool
      @session.binding_state(name).try(&.bound?) == true &&
        @session.exclusive_index_range_local_bound?(name)
    end
  end
end
