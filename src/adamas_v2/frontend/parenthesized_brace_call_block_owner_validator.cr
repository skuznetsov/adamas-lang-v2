module AdamasV2
  # Independently proves the narrow ParenthesizedDirect brace-block corridor.
  # The transient parser grant authorizes construction; this validator checks
  # the immutable source-authenticated parent and child slots before publish.
  private class ParenthesizedBraceCallBlockOwnerValidator
    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @layout : SyntaxSourceLayout
    @visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?)

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?),
    )
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def brace_block?(node : SyntaxNode) : Bool
      node.kind.block? && node.span.start_byte < @revision.byte_size &&
        @revision.byte_at(node.span.start_byte) == '{'.ord.to_u8
    end

    def validate!(
      wrapper : SyntaxNode,
      call : SyntaxNode,
      block : SyntaxNode,
      wrapper_index : Int32,
      parent_index : Array(Int32),
    ) : Nil
      unless brace_block?(block) && call.kind.call? && call.call_form == CallForm::ParenthesizedDirect &&
             call.children.size == 1 && block.children.size == 1 &&
             @nodes[block.children.first.index.to_i32]?.try(&.kind.call?) == true &&
             wrapper.kind.call_with_block? && wrapper.children.size == 2 &&
             wrapper.children.first == call.ref && wrapper.children.last == block.ref
        raise ArgumentError.new("brace CallWithBlock requires one ordered-argument ParenthesizedDirect Call")
      end

      assignment_index = parent_index[wrapper_index]
      unless assignment_index >= 0
        raise ArgumentError.new("brace ParenthesizedDirect CallWithBlock must be a local assignment RHS")
      end
      assignment = @nodes[assignment_index]
      target_ref = assignment.children.first?
      value_ref = assignment.children.last?
      unless assignment.kind.assign? && assignment.children.size == 2 && value_ref == wrapper.ref && target_ref &&
             @nodes[target_ref.index.to_i32].kind.var?
        raise ArgumentError.new("brace ParenthesizedDirect CallWithBlock must be the complete RHS of a simple local Assign")
      end

      outer_block_index = parent_index[assignment_index]
      unless outer_block_index >= 0
        raise ArgumentError.new("brace ParenthesizedDirect assignment must be a direct CallBlockBody statement")
      end
      outer_block = @nodes[outer_block_index]
      unless outer_block.kind.block? && outer_block.children.includes?(assignment.ref) &&
             @layout.keyword_matches_at?(outer_block.span.start_byte, "do") &&
             outer_block.end_span.try { |ending| @layout.keyword_span_matches?(ending, "end") } == true
        raise ArgumentError.new("brace ParenthesizedDirect assignment must belong directly to an existing do/end Block")
      end

      outer_wrapper_index = parent_index[outer_block_index]
      unless outer_wrapper_index >= 0
        raise ArgumentError.new("brace ParenthesizedDirect assignment requires an existing outer CallWithBlock")
      end
      outer_wrapper = @nodes[outer_wrapper_index]
      outer_call_ref = outer_wrapper.children.first?
      unless outer_wrapper.kind.call_with_block? && outer_wrapper.children.size == 2 &&
             outer_wrapper.children.last == outer_block.ref && outer_call_ref
        raise ArgumentError.new("brace ParenthesizedDirect assignment requires the second child Block of an outer CallWithBlock")
      end
      outer_call = @nodes[outer_call_ref.index.to_i32]
      unless outer_call.receiver_call_block_owner? ||
             (outer_call.call_form == CallForm::Implicit && outer_call.children.empty?)
        raise ArgumentError.new("brace ParenthesizedDirect assignment requires an already admitted receiver or childless implicit do owner")
      end

      unless source_authenticated_nominal_method_body_ancestor?(outer_wrapper_index, parent_index)
        raise ArgumentError.new("brace ParenthesizedDirect assignment requires a source-authenticated nominal MethodDef owner")
      end
    end

    private def source_authenticated_nominal_method_body_ancestor?(node_index : Int32, parent_index : Array(Int32)) : Bool
      cursor = node_index
      while cursor >= 0
        parent = parent_index[cursor]?
        return false unless parent && parent >= 0

        ancestor = @nodes[parent]
        if ancestor.kind.method_body?
          method_index = parent_index[parent]?
          return false unless method_index && method_index >= 0 && @nodes[method_index].kind.method_def? &&
                              @nodes[method_index].children.last? == ancestor.ref
          return source_authenticated_nominal_method_owner?(method_index, parent_index)
        end
        cursor = parent
      end
      false
    end

    private def source_authenticated_nominal_method_owner?(method_index : Int32, parent_index : Array(Int32)) : Bool
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def?

      first_child = method.children.first?
      if first_child && @nodes[first_child.index.to_i32].kind.method_self_receiver?
        member_index = parent_index[method_index]?
        return false unless member_index && member_index >= 0
        member = @nodes[member_index]
        if member.kind.visibility_modifier?
          fact = @visibility_receiver_method_owner_facts[method_index]?
          return false unless fact && fact.method_ref == method.ref && fact.visibility_ref == member.ref
          body_index = parent_index[member_index]?
          return false unless body_index && body_index >= 0 && fact.nominal_body_ref == @nodes[body_index].ref
          owner_index = parent_index[body_index]?
          return false unless owner_index && owner_index >= 0
          return fact.nominal_owner_ref == @nodes[owner_index].ref
        end

        return !DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parent_index).nil?
      end

      ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout).valid?(
        method_index,
        parent_index,
        allow_visibility_wrapper: true
      )
    end
  end
end
