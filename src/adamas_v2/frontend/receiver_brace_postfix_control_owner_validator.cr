require "set"

module AdamasV2
  # Reconciles source-authenticated postfix brace conditions with exact tree
  # slots and admitted nominal method-statement ancestry.
  private class ReceiverBracePostfixControlOwnerValidator
    OWNER_MESSAGE           = "postfix receiver brace condition must be owned by an admitted nominal method statement body"
    SHAPE_MESSAGE           = "postfix receiver brace condition must match its source-authenticated receiver and brace spans"
    CALL_VAR_SOURCE_MESSAGE = "postfix receiver brace Call/Var subtree differs from source-authenticated geometry"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @index : ReceiverBracePostfixControlSourceIndex
    @if_chain_index : IfChainSourceIndex
    @prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator
    @if_chain_members : Set(NodeRef)
    @layout : SyntaxSourceLayout
    @visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?)
    @body_validator : ReceiverBracePostfixControlBodyValidator
    @postfix_controls_by_condition : Hash(Tuple(Int64, Int64, String), Array(SyntaxNode))

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @index : ReceiverBracePostfixControlSourceIndex,
      @if_chain_index : IfChainSourceIndex,
      @if_chain_members : Set(NodeRef),
      @visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?),
      prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator? = nil,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @prefix_loop_source_shape_validator = prefix_loop_source_shape_validator ||
                                            PrefixLoopSourceShapeValidator.new(@revision, @layout, @nodes, @if_chain_index)
      @body_validator = ReceiverBracePostfixControlBodyValidator.new
      @postfix_controls_by_condition = Hash(Tuple(Int64, Int64, String), Array(SyntaxNode)).new
      index_postfix_controls
    end

    def validate_ownership!(parents : Array(Int32)) : Set(NodeRef)
      sealed = Set(NodeRef).new

      facts_by_condition = @index.facts.group_by do |fact|
        {fact.keyword_start_byte, fact.condition_start_byte, fact.condition_end_byte, fact.keyword}
      end
      facts_by_condition.values.sort_by { |facts| facts.first.keyword_start_byte }.each do |facts|
        fact = facts.first
        candidates = postfix_controls_for(fact)
        unless candidates.size == 1
          raise ArgumentError.new("source postfix receiver brace condition must identify one If/Unless node")
        end
        control = candidates.first
        sealed.concat(validate_control!(control, facts))
        validate_admitted_owner!(control, parents)
        sealed << control.ref
      end

      sealed
    end

    private def postfix_controls_for(fact : ReceiverBracePostfixControlSourceFact) : Array(SyntaxNode)
      @postfix_controls_by_condition[{fact.condition_start_byte, fact.condition_end_byte, fact.keyword}]? || [] of SyntaxNode
    end

    private def index_postfix_controls : Nil
      @nodes.each do |node|
        next unless node.end_span.nil? && node.children.size == 3
        keyword = if node.kind.if?
                    "if"
                  elsif node.kind.unless?
                    "unless"
                  else
                    next
                  end
        condition = @nodes[node.children.first.index.to_i32]?
        next unless condition
        key = {condition.span.start_byte, condition.span.end_byte, keyword}
        candidates = @postfix_controls_by_condition[key]? || [] of SyntaxNode
        candidates << node
        @postfix_controls_by_condition[key] = candidates
      end
    end

    private def validate_control!(
      control : SyntaxNode,
      facts : Array(ReceiverBracePostfixControlSourceFact),
    ) : Array(NodeRef)
      fact = facts.first? || raise ArgumentError.new(SHAPE_MESSAGE)
      children = resolved_children(control)
      condition = children[0]?
      then_body = children[1]?
      nop = children[2]?
      unless condition && then_body && nop &&
             condition.span.start_byte == fact.condition_start_byte && condition.span.end_byte == fact.condition_end_byte &&
             control.span.start_byte == then_body.span.start_byte && control.span.end_byte == fact.condition_end_byte &&
             nop.kind.nop? && nop.children.empty? && nop.span.start_byte == fact.condition_end_byte &&
             nop.span.end_byte == fact.condition_end_byte && @layout.span_matches_at?(fact.keyword_start_byte, fact.keyword) &&
             fact.keyword_end_byte == fact.keyword_start_byte + fact.keyword.bytesize.to_i64
        raise ArgumentError.new(SHAPE_MESSAGE)
      end

      wrappers = call_with_block_descendants(condition).sort_by(&.span.start_byte)
      ordered_facts = facts.sort_by(&.brace_start_byte)
      raise ArgumentError.new(SHAPE_MESSAGE) unless wrappers.size == ordered_facts.size

      sealed = [] of NodeRef
      wrappers.zip(ordered_facts).each do |wrapper, wrapper_fact|
        validate_wrapper!(wrapper, wrapper_fact)
        block = @nodes[wrapper.children.last.index.to_i32]
        sealed << wrapper.ref
        sealed << block.ref
      end

      unless then_body.span.end_byte <= fact.keyword_start_byte &&
             @layout.skip_syntax_trivia(then_body.span.end_byte, fact.keyword_start_byte) == fact.keyword_start_byte
        raise ArgumentError.new(SHAPE_MESSAGE)
      end

      sealed
    end

    private def validate_wrapper!(wrapper : SyntaxNode, fact : ReceiverBracePostfixControlSourceFact) : Nil
      unless wrapper.kind.call_with_block? && wrapper.children.size == 2 &&
             wrapper.span.start_byte == fact.receiver_start_byte && wrapper.span.end_byte == fact.brace_end_byte
        raise ArgumentError.new(SHAPE_MESSAGE)
      end

      call = @nodes[wrapper.children.first.index.to_i32]?
      block = @nodes[wrapper.children.last.index.to_i32]?
      call_name_span = call.try(&.name_span)
      unless call && block && call.kind.call? && call.call_form == CallForm::Receiver && call.children.size == 1 &&
             call.span.start_byte == fact.receiver_start_byte && call.span.end_byte == fact.method_name_end_byte &&
             call.name == String.new(@revision.bytes[fact.method_name_start_byte.to_i32...fact.method_name_end_byte.to_i32]) &&
             call_name_span && call_name_span.start_byte == fact.method_name_start_byte &&
             call_name_span.end_byte == fact.method_name_end_byte && @layout.span_matches?(call_name_span, call.name.not_nil!) &&
             @layout.skip_horizontal_only(call.span.end_byte, fact.brace_start_byte) == fact.brace_start_byte &&
             block.kind.block? && block.span.start_byte == fact.brace_start_byte && block.span.end_byte == fact.brace_end_byte &&
             block.end_span.try { |ending| ending.start_byte == fact.brace_end_byte - 1 && ending.end_byte == fact.brace_end_byte } == true &&
             block.header_span.try { |header| header.start_byte == fact.header_start_byte && header.end_byte == fact.header_end_byte } == true &&
             block.block_parameters.size == 1 && block.children.size == 1
        raise ArgumentError.new(SHAPE_MESSAGE)
      end

      parameter = block.block_parameters.first?
      unless parameter && parameter.name == fact.parameter_name &&
             parameter.name_span.start_byte == fact.parameter_start_byte && parameter.name_span.end_byte == fact.parameter_end_byte
        raise ArgumentError.new(SHAPE_MESSAGE)
      end

      body = @nodes[block.children.first.index.to_i32]?
      if body && @body_validator.contains_nested_block_or_callback?(body, @nodes)
        raise ArgumentError.new("postfix receiver brace body cannot contain a nested callback")
      end
      unless body && body.span.start_byte == fact.body_start_byte && body.span.end_byte == fact.body_end_byte &&
             @body_validator.valid?(body, fact.parameter_name, @nodes)
        raise ArgumentError.new("postfix receiver brace body must be source-bound to its one simple block parameter")
      end
      unless source_bound_var_subtree?(call) && source_bound_var_subtree?(body)
        raise ArgumentError.new(CALL_VAR_SOURCE_MESSAGE)
      end
      validate_body_source_binding!(body, fact)
    end

    private def call_with_block_descendants(root : SyntaxNode) : Array(SyntaxNode)
      result = [] of SyntaxNode
      pending = [root.ref]
      inspected = 0
      until pending.empty?
        inspected += 1
        raise ArgumentError.new(SHAPE_MESSAGE) if inspected > @nodes.size
        ref = pending.pop
        node = @nodes[ref.index.to_i32]?
        raise ArgumentError.new(SHAPE_MESSAGE) unless node && node.ref == ref
        if node.kind.call_with_block?
          result << node
          # A brace callback is an operand boundary. Its body is validated by
          # validate_wrapper!, so nested callbacks must not be counted as
          # sibling postfix-condition operands here.
          next
        end
        node.children.each { |child| pending << child }
      end
      result
    end

    private def validate_body_source_binding!(body : SyntaxNode, fact : ReceiverBracePostfixControlSourceFact) : Nil
      return if body.kind.call?

      operands = body.children
      unless operands.size == 2 && comparison_source_bound?(operands[0], ">=", fact.parameter_name) &&
             comparison_source_bound?(operands[1], "<=", fact.parameter_name)
        raise ArgumentError.new("postfix receiver brace And body requires ordered >= and <= comparisons bound to its parameter")
      end
    end

    private def source_bound_var_subtree?(root : SyntaxNode) : Bool
      pending = [root.ref]
      visited = Array(Bool).new(@nodes.size, false)
      inspected = 0

      until pending.empty?
        inspected += 1
        return false if inspected > @nodes.size

        ref = pending.pop
        index = ref.index.to_i32
        return false unless index >= 0 && index < @nodes.size
        return false if visited[index]

        visited[index] = true
        node = @nodes[index]?
        return false unless node && node.ref == ref

        if node.kind.var?
          name = node.name
          return false unless name && @layout.span_matches?(node.span, name)
        end

        node.children.each do |child|
          child_index = child.index.to_i32
          return false unless child_index >= 0 && child_index < @nodes.size
          pending << child
        end
      end

      true
    end

    private def comparison_source_bound?(ref : NodeRef, operator : String, parameter_name : String) : Bool
      node = @nodes[ref.index.to_i32]?
      return false unless node && node.kind.call? && node.name == operator && node.call_form == CallForm::Operator && node.children.size == 2
      left = @nodes[node.children[0].index.to_i32]?
      right = @nodes[node.children[1].index.to_i32]?
      operator_span = node.name_span
      return false unless left && right && operator_span && left.kind.var? && left.name == parameter_name &&
                          @layout.span_matches?(left.span, parameter_name)
      return false unless @layout.span_matches?(operator_span, operator) &&
                          @layout.skip_syntax_trivia(left.span.end_byte, operator_span.start_byte) == operator_span.start_byte &&
                          operator_span.end_byte <= right.span.start_byte &&
                          @layout.skip_syntax_trivia(operator_span.end_byte, right.span.start_byte) == right.span.start_byte
      return false unless right.kind.number_literal?

      payload = right.integer_literal
      return false unless payload && payload.kind.hex_u_int8? && @layout.span_matches?(right.span, payload.raw_spelling)

      true
    end

    private def validate_admitted_owner!(control : SyntaxNode, parents : Array(Int32)) : Nil
      current_index = control.ref.index.to_i32
      reached_case_arm = false
      remaining = @nodes.size

      while remaining > 0
        remaining -= 1
        parent_index = parents[current_index]?
        return owner_refusal unless parent_index && parent_index >= 0
        parent = @nodes[parent_index]?
        return owner_refusal unless parent
        child_slot = parent.children.index(@nodes[current_index].ref)
        return owner_refusal unless child_slot

        if parent.kind.expressions?
          return owner_refusal unless parent.children.size >= 2
          current_index = parent_index
          next
        end

        if parent.kind.if? || parent.kind.unless?
          allowed = child_slot == 1 || (child_slot == 2 && (explicit_else_body?(parent) || source_linked_chain_child?(parent, @nodes[current_index])))
          return owner_refusal unless allowed
          current_index = parent_index
          next
        end

        if parent.kind.while? || parent.kind.until?
          return owner_refusal unless child_slot == 1 && @prefix_loop_source_shape_validator.valid_loop?(parent)
          current_index = parent_index
          next
        end

        if parent.kind.when_body? || parent.kind.else_arm?
          reached_case_arm = true
          current_index = parent_index
          next
        end

        if parent.kind.when_arm?
          return owner_refusal unless child_slot == 1
          reached_case_arm = true
          current_index = parent_index
          next
        end

        if parent.kind.case?
          return owner_refusal unless child_slot > 0
          reached_case_arm = true
          current_index = parent_index
          next
        end

        if parent.kind.block?
          return owner_refusal
        end

        if parent.kind.call_with_block?
          return owner_refusal
        end

        if parent.kind.method_body?
          method_index = parents[parent_index]?
          return owner_refusal unless method_index && method_index >= 0 && valid_method_host?(method_index, parents, reached_case_arm)
          return
        end

        return owner_refusal
      end
      owner_refusal
    end

    private def valid_method_host?(
      method_index : Int32,
      parents : Array(Int32),
      reached_case_arm : Bool,
    ) : Bool
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def?
      if method.children.size == 2 && @nodes[method.children[0].index.to_i32].kind.method_signature? &&
         @nodes[method.children[1].index.to_i32].kind.method_body?
        return ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout).valid?(
          method_index,
          parents,
          allow_visibility_wrapper: true
        )
      end

      return false unless method.children.size == 3 &&
                          @nodes[method.children[0].index.to_i32].kind.method_self_receiver? &&
                          @nodes[method.children[1].index.to_i32].kind.method_signature? &&
                          @nodes[method.children[2].index.to_i32].kind.method_body? &&
                          authenticated_direct_self_host?(method_index, method, parents)
      return DirectSelfNominalMethodOwnerValidator.new(@nodes, @layout).valid_for_case?(method_index, parents) if reached_case_arm

      return true if visibility_direct_self_host?(method_index, method, parents)

      DirectSelfNominalMethodOwnerValidator.new(@nodes, @layout).valid?(method_index, parents)
    end

    private def visibility_direct_self_host?(method_index : Int32, method : SyntaxNode, parents : Array(Int32)) : Bool
      wrapper_index = parents[method_index]?
      return false unless wrapper_index && wrapper_index >= 0
      wrapper = @nodes[wrapper_index]?
      return false unless wrapper && wrapper.kind.visibility_modifier?
      fact = @visibility_receiver_method_owner_facts[method_index]?
      return false unless fact && fact.method_ref == method.ref && fact.visibility_ref == wrapper.ref
      body_index = method.children[2].index.to_i32
      body = @nodes[body_index]?
      return false unless body && body.kind.method_body? && body.ref == method.children[2] && parents[body_index]? == method_index
      nominal_body_index = parents[wrapper_index]?
      return false unless nominal_body_index && nominal_body_index >= 0 && fact.nominal_body_ref == @nodes[nominal_body_index].ref
      owner_index = parents[nominal_body_index]?
      return false unless owner_index && owner_index >= 0
      fact.nominal_owner_ref == @nodes[owner_index].ref
    end

    private def authenticated_direct_self_host?(method_index : Int32, method : SyntaxNode, parents : Array(Int32)) : Bool
      method_parent_index = parents[method_index]?
      if method_parent_index && method_parent_index >= 0
        wrapper = @nodes[method_parent_index]?
        if wrapper && wrapper.kind.visibility_modifier?
          fact = @visibility_receiver_method_owner_facts[method_index]?
          return false unless fact && fact.method_ref == method.ref && fact.visibility_ref == wrapper.ref
          body_index = method.children[2].index.to_i32
          body = @nodes[body_index]?
          return false unless body && body.kind.method_body? && body.ref == method.children[2] && parents[body_index]? == method_index
          nominal_body_index = parents[method_parent_index]?
          return false unless nominal_body_index && nominal_body_index >= 0 && fact.nominal_body_ref == @nodes[nominal_body_index].ref
          owner_index = parents[nominal_body_index]?
          return false unless owner_index && owner_index >= 0 && fact.nominal_owner_ref == @nodes[owner_index].ref
          return true
        end
      end
      !DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parents).nil?
    end

    private def explicit_else_body?(parent : SyntaxNode) : Bool
      children = resolved_children(parent)
      parent.end_span != nil && children.size == 3 && children[2].kind != SyntaxNodeKind::Nop
    end

    private def source_linked_chain_child?(previous : SyntaxNode, current : SyntaxNode) : Bool
      return false unless previous.kind.if? && current.kind.if?
      member = @if_chain_index.member_at(previous.span.start_byte)
      following = @if_chain_index.member_at(current.span.start_byte)
      return false unless member && following && @if_chain_members.includes?(previous.ref) && @if_chain_members.includes?(current.ref) &&
                          member.outgoing? && member.outgoing_marker_start_byte == current.span.start_byte &&
                          following.incoming_marker_start_byte == current.span.start_byte &&
                          member.control_start_byte == following.control_start_byte
      control = @if_chain_index.control_at(member.control_start_byte)
      return false unless control && previous.children[2]? == current.ref &&
                          previous.span.end_byte == control.end_end_byte && current.span.end_byte == control.end_end_byte
      previous.end_span.try { |span| span.start_byte == control.end_start_byte && span.end_byte == control.end_end_byte } == true &&
        current.end_span.try { |span| span.start_byte == control.end_start_byte && span.end_byte == control.end_end_byte } == true
    end

    private def brace_block?(node : SyntaxNode) : Bool
      node.kind.block? && node.span.start_byte < @revision.byte_size && @revision.byte_at(node.span.start_byte) == '{'.ord.to_u8
    end

    private def resolved_children(node : SyntaxNode) : Array(SyntaxNode)
      node.children.map { |ref| @nodes[ref.index.to_i32] }
    end

    private def owner_refusal : NoReturn
      raise ArgumentError.new(OWNER_MESSAGE)
    end
  end
end
