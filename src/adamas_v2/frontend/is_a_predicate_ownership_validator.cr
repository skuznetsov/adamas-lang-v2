module AdamasV2
  # Keeps IsAPredicate's measured expression and nominal-method owner slots
  # local to this syntax node. This validator does not grant general
  # expression, type, or nominal-member ownership.
  private class IsAPredicateOwnershipValidator
    @brace_call_block_routes : Array(Bool)
    @common_call_block_routes : Array(Bool)
    @exception_handler_owner : ExceptionHandlerOwnershipValidator?
    @type_tree_validator : IsAPredicateTypeTreeValidator
    @postfix_control_source_edges : PostfixControlSourceEdgeFact

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @brace_call_block_routes : Array(Bool),
      @common_call_block_routes : Array(Bool),
      @exception_handler_owner : ExceptionHandlerOwnershipValidator? = nil,
    )
      @type_tree_validator = IsAPredicateTypeTreeValidator.new(@revision, @nodes)
      @postfix_control_source_edges = PostfixControlSourceEdgeFact.new(
        @nodes, SyntaxSourceLayout.new(@revision)
      )
    end

    # Called by ParseSession before arena publication. Returning the first
    # offending node lets the parser report a typed, tree-free refusal.
    def first_unadmitted : SyntaxNode?
      first_predicate = @nodes.find(&.kind.is_a_predicate?)
      return nil unless first_predicate
      return first_predicate unless @revision.valid_utf8? && valid_tree_routes?

      parent_index, parent_slot = build_parent_routes
      @nodes.each_with_index do |node, index|
        next unless node.kind.is_a_predicate?
        return node unless valid_receiver?(index) && valid_type_target?(index) &&
                           valid_owner_corridor?(index, parent_index, parent_slot)
      end
      nil
    end

    # SyntaxTreeValidator calls this after reference, reachability, and shape
    # validation have established a complete immutable tree.
    def validate_ownership!(parent_index : Array(Int32)) : Nil
      slots = parent_slots
      @nodes.each_with_index do |node, index|
        next unless node.kind.is_a_predicate?
        unless valid_receiver?(index) && valid_type_target?(index) &&
               valid_owner_corridor?(index, parent_index, slots)
          raise ArgumentError.new("IsAPredicate is outside an admitted source-owned expression/type slot")
        end
      end
    end

    private def valid_tree_routes? : Bool
      return false if @nodes.empty? || @root.index < 0 || @root.index >= @nodes.size
      root_index = @root.index.to_i32
      return false unless root_index == @nodes.size - 1 && @nodes[root_index].ref == @root

      counts = Array(Int32).new(@nodes.size, 0)
      @nodes.each do |node|
        node.children.each do |ref|
          return false if ref.index < 0 || ref.index >= @nodes.size
          child_index = ref.index.to_i32
          return false unless @nodes[child_index].ref == ref
          counts[child_index] += 1
          return false if counts[child_index] > 1
        end
      end
      counts[root_index] == 0 && counts.each_with_index.all? { |count, index| index == root_index || count == 1 }
    end

    private def build_parent_routes : Tuple(Array(Int32), Array(Int32))
      parents = Array(Int32).new(@nodes.size, -1)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          parents[child] = parent.to_i32
          slots[child] = slot.to_i32
        end
      end
      {parents, slots}
    end

    private def parent_slots : Array(Int32)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          slots[child] = slot.to_i32 if child >= 0 && child < slots.size
        end
      end
      slots
    end

    private def valid_receiver?(predicate_index : Int32) : Bool
      predicate = @nodes[predicate_index]?
      return false unless predicate && predicate.children.size == 2

      receiver_ref = predicate.children[0]
      return false if receiver_ref.index < 0 || receiver_ref.index >= @nodes.size
      receiver = @nodes[receiver_ref.index.to_i32]
      case receiver.kind
      when .var?, .instance_variable?
        receiver.children.empty?
      when .expressions_paren?
        children = receiver.children
        return false unless children.size == 1
        child_ref = children.first
        return false if child_ref.index < 0 || child_ref.index >= @nodes.size
        child = @nodes[child_ref.index.to_i32]
        # The measured grouped receiver is exactly `(value)`. Grouping a
        # postfix/call/index expression must not turn that expression into an
        # admitted IsA receiver.
        child.kind.var? && child.children.empty?
      when .call?
        case receiver.call_form
        when CallForm::Implicit
          receiver.children.empty?
        when CallForm::Receiver
          children = receiver.children
          return false unless children.size == 1 && children.first.index >= 0 &&
                              children.first.index < @nodes.size
          child = @nodes[children.first.index.to_i32]
          (child.kind.var? && child.children.empty?) ||
            (child.kind.call? && child.call_form == CallForm::Implicit && child.children.empty?)
        else
          false
        end
      else
        false
      end
    end

    private def valid_type_target?(predicate_index : Int32) : Bool
      predicate = @nodes[predicate_index]
      return false unless predicate.children.size == 2

      type_ref = predicate.children[1]
      return false unless predicate.children[0].index >= 0 && predicate.children[0].index < @nodes.size
      @type_tree_validator.valid?(type_ref)
    end

    private def valid_owner_corridor?(predicate_index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      current = predicate_index
      postfix_control : Tuple(Int32, NodeRef, Bool)? = nil
      steps = 0
      while steps < @nodes.size
        return true if current == @root.index

        owner_index = parents[current]?
        return false unless owner_index && owner_index >= 0
        owner = @nodes[owner_index]
        slot = slots[current]?
        return false unless slot && slot >= 0

        case owner.kind
        when .method_body?
          return valid_direct_method_body_owner?(owner_index, slot, current, parents)
        when .function_body?
          return valid_direct_function_body_owner?(owner_index, slot, current, parents)
        end
        if owner.kind.proc_literal_body?
          return valid_direct_proc_literal_body_owner?(owner_index, slot, current, parents)
        end
        if owner.kind.block?
          if control = postfix_control
            return false unless control[2]
            return postfix_control_call_block_body_edge?(
              owner_index, slot, control[0], control[1], parents, slots
            ) || proc_body_call_block_body_edge?(owner_index, slot, parents)
          end
          return proc_body_call_block_body_edge?(owner_index, slot, parents)
        end
        if owner.kind.in?(SyntaxNodeKind::If, SyntaxNodeKind::Unless) && slot == 0 && owner.end_span.nil?
          postfix_control ||= {
            owner_index,
            owner.ref,
            authenticated_postfix_control?(owner_index, parents),
          }
        end
        if owner.kind.call_with_block?
          return false unless brace_call_block_route?(owner_index) &&
                              owner.children.size == 2 && slot.in?(0, 1)
        end
        return true if @exception_handler_owner.try(&.proc_body_expression_edge?(owner_index, slot)) == true

        current = owner_index
        steps += 1
      end
      false
    end

    private def proc_body_call_block_body_edge?(block_index : Int32, slot : Int32, parents : Array(Int32)) : Bool
      block = @nodes[block_index]
      return false unless block.children.size == 1 && slot == 0
      call_block_index = parents[block_index]?
      return false unless call_block_index && call_block_index >= 0 && brace_call_block_route?(call_block_index)
      call_block = @nodes[call_block_index]
      call_block.kind.call_with_block? && call_block.children.size == 2 && call_block.children[1] == block.ref
    end

    private def postfix_control_call_block_body_edge?(
      block_index : Int32,
      block_slot : Int32,
      control_index : Int32,
      control_ref : NodeRef,
      parents : Array(Int32),
      slots : Array(Int32),
    ) : Bool
      return false unless valid_node_index?(block_index) && valid_node_index?(control_index)
      block = @nodes[block_index]
      control = @nodes[control_index]
      return false unless control.ref == control_ref &&
                          parents[control_index]? == block_index && slots[control_index]? == block_slot &&
                          block.children[block_slot]? == control.ref &&
                          authenticated_postfix_control?(control_index, parents)

      call_block_index = parents[block_index]?
      return false unless call_block_index && call_block_index >= 0 &&
                          slots[block_index]? == 1 && common_call_block_route?(call_block_index)
      call_block = @nodes[call_block_index]?
      return false unless call_block
      call_block.kind.call_with_block? && call_block.children.size == 2 &&
        call_block.children[1] == block.ref
    end

    private def authenticated_postfix_control?(control_index : Int32, parents : Array(Int32)) : Bool
      @postfix_control_source_edges.valid?(control_index, parents) ||
        @postfix_control_source_edges.valid_after_consumed_body_delimiter?(control_index, parents)
    end

    private def valid_node_index?(index : Int32) : Bool
      index >= 0 && index < @nodes.size
    end

    private def brace_call_block_route?(call_block_index : Int32) : Bool
      call_block_index >= 0 && call_block_index < @brace_call_block_routes.size &&
        @brace_call_block_routes[call_block_index]
    end

    private def common_call_block_route?(call_block_index : Int32) : Bool
      call_block_index >= 0 && call_block_index < @common_call_block_routes.size &&
        @common_call_block_routes[call_block_index]
    end

    private def valid_direct_method_body_owner?(
      body_index : Int32,
      body_slot : Int32,
      statement_index : Int32,
      parents : Array(Int32),
    ) : Bool
      body = @nodes[body_index]
      return false if body_slot < 0 || body_slot >= body.children.size || body.children[body_slot].index != statement_index

      method_index = parents[body_index]?
      return false unless method_index && method_index >= 0
      method = @nodes[method_index]
      return false unless method.kind.method_def? && method.children.last? == body.ref

      layout = SyntaxSourceLayout.new(@revision)
      receiver_free = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, layout)
        .valid?(method_index, parents, allow_visibility_wrapper: false)
      direct_self = DirectSelfNominalMethodOwnerValidator.new(@nodes, layout).valid?(method_index, parents)
      root_callable = ReturnWhileOwnershipValidator.new(@revision, @nodes, @root)
        .valid_root_callable_owner?(method_index, parents)
      receiver_free || direct_self || root_callable
    end

    private def valid_direct_function_body_owner?(
      body_index : Int32,
      body_slot : Int32,
      statement_index : Int32,
      parents : Array(Int32),
    ) : Bool
      body = @nodes[body_index]?
      return false unless body && body.kind.function_body? && body_slot >= 0 && body.children[body_slot]?.try(&.index) == statement_index

      function_index = parents[body_index]?
      return false unless function_index && function_index >= 0
      function = @nodes[function_index]?
      return false unless function && function.kind.function_def? && function.children.last? == body.ref

      ReturnWhileOwnershipValidator.new(@revision, @nodes, @root)
        .valid_root_callable_owner?(function_index, parents)
    end

    private def valid_direct_proc_literal_body_owner?(
      body_index : Int32,
      body_slot : Int32,
      statement_index : Int32,
      parents : Array(Int32),
    ) : Bool
      body = @nodes[body_index]?
      statement = @nodes[statement_index]?
      return false unless body && body.kind.proc_literal_body? && statement && body.children[body_slot]? == statement.ref
      proc_index = parents[body_index]?
      return false unless proc_index && proc_index >= 0
      proc_literal = @nodes[proc_index]?
      return false unless proc_literal
      proc_literal.kind.proc_literal? && proc_literal.children.last? == body.ref
    end
  end
end
