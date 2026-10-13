module AdamasV2
  # Parses the first deliberately narrow exclusive-range index form. Range
  # recognition is scoped to receiver-bearing method bodies and does not enter
  # the ordinary expression grammar.
  private class ExclusiveIndexRangeParser
    @session : ParseSession

    def initialize(@session : ParseSession)
    end

    def parse_index(receiver : NodeRef, &parse_expression : -> NodeRef) : NodeRef
      return yield unless @session.exclusive_index_range_method_scope? &&
                          @session.node_for(receiver).kind.var?

      @session.with_exclusive_index_range_delimiter_tokens do
        parse_index_with_range_delimiter { yield }
      end
    end

    private def parse_index_with_range_delimiter(&parse_expression : -> NodeRef) : NodeRef
      lower = @session.current_token
      return yield unless lower && variable_token?(lower) && contiguous_range_tokens?(lower)

      unless bound_variable?(lower.value)
        @session.unsupported(lower.span, "exclusive index range endpoints must be bound local variables")
      end

      delimiter = @session.raw_item_at(1).as?(ParseToken)
      unless delimiter && delimiter.kind == LexTokenKind::ExclusiveIndexRangeDelimiter
        @session.unsupported(lower.span, "exclusive index range delimiter must be three contiguous dots")
      end

      upper = @session.raw_item_at(2).as?(ParseToken)
      unless upper && variable_token?(upper) && bound_variable?(upper.value)
        span = upper.try(&.span) || delimiter.not_nil!.span
        @session.unsupported(span, "exclusive index range endpoints must be bound local variables")
      end

      @session.consume_item
      current_delimiter = @session.current_token
      unless current_delimiter && current_delimiter.same_occurrence?(delimiter.not_nil!)
        @session.unsupported(delimiter.not_nil!.span, "exclusive index range delimiter changed during parsing")
      end
      @session.consume_item
      current_upper = @session.current_token
      unless current_upper && current_upper.same_occurrence?(upper.not_nil!)
        @session.unsupported(upper.not_nil!.span, "exclusive index range upper endpoint changed during parsing")
      end
      @session.consume_item

      lower_ref = @session.append(SyntaxNodeKind::Var, lower.span, name: lower.value)
      upper_ref = @session.append(SyntaxNodeKind::Var, upper.not_nil!.span, name: upper.not_nil!.value)
      @session.append(
        SyntaxNodeKind::RangeLiteral,
        @session.source_span(lower.span.start_byte, upper.not_nil!.span.end_byte),
        value: "...",
        children: [lower_ref, upper_ref]
      )
    end

    # Called at the completed statement boundary, after call-block attachment
    # and specialized assignment dispatch. It converts a recognized range in
    # any unadmitted expression owner into an ordinary Unsupported parse result
    # instead of allowing immutable-tree validation to fail on parser output.
    def validate_statement_root!(root : NodeRef) : Nil
      validate_expression_node!(root, true, false)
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

    private def contiguous_range_tokens?(lower : ParseToken) : Bool
      return false unless @session.raw_item_at(0).as?(ParseToken).try(&.same_occurrence?(lower))

      delimiter = @session.raw_item_at(1).as?(ParseToken)
      return false unless delimiter.try(&.kind.exclusive_index_range_delimiter?) == true

      upper = @session.raw_item_at(2).as?(ParseToken)
      return false unless upper && variable_token?(upper)
      return false unless lower.span.end_byte == delimiter.not_nil!.span.start_byte &&
                          delimiter.not_nil!.span.end_byte == upper.span.start_byte &&
                          delimiter.not_nil!.value == "..."

      true
    end

    private def variable_token?(token : ParseToken) : Bool
      token.kind.identifier? && token.value != "_"
    end

    private def bound_variable?(name : String) : Bool
      @session.binding_state(name).try(&.bound?) == true &&
        @session.exclusive_index_range_local_bound?(name)
    end
  end
end
