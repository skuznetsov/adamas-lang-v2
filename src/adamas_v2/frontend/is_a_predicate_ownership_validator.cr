module AdamasV2
  # Keeps IsAPredicate's measured expression and nominal-method owner slots
  # local to this syntax node. This validator does not grant general
  # expression, type, or nominal-member ownership.
  private class IsAPredicateOwnershipValidator
    @proc_body_call_block_routes : Array(Bool)
    @exception_handler_owner : ExceptionHandlerOwnershipValidator?

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @proc_body_call_block_routes : Array(Bool),
      @exception_handler_owner : ExceptionHandlerOwnershipValidator? = nil,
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
      return false if type_ref.index < 0 || type_ref.index >= @nodes.size
      type_index = type_ref.index.to_i32
      type = @nodes[type_index]
      return false unless predicate.children[0].index >= 0 && predicate.children[0].index < @nodes.size

      case type.kind
      when .path?
        valid_path_node?(type)
      when .generic_type?
        type.children.size >= 2 && type.children.all? { |child| child.index >= 0 && child.index < @nodes.size && valid_path_node?(@nodes[child.index.to_i32]) }
      when .union_type?
        type.children.size >= 2 && type.children.all? { |child| child.index >= 0 && child.index < @nodes.size && valid_path_node?(@nodes[child.index.to_i32]) }
      when .nilable_type?
        type.children.size == 1 && type.children.first.index >= 0 && type.children.first.index < @nodes.size &&
          valid_path_node?(@nodes[type.children.first.index.to_i32])
      else
        false
      end
    end

    private def valid_path_node?(node : SyntaxNode) : Bool
      node.kind.path? && !node.children.empty? && node.children.all? do |ref|
        ref.index >= 0 && ref.index < @nodes.size && @nodes[ref.index.to_i32].kind.path_segment?
      end
    end

    private def valid_owner_corridor?(predicate_index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      current = predicate_index
      steps = 0
      while steps < @nodes.size
        owner_index = parents[current]?
        return false unless owner_index && owner_index >= 0
        owner = @nodes[owner_index]
        slot = slots[current]?
        return false unless slot

        if owner.kind.method_body?
          return valid_direct_method_body_owner?(owner_index, slot, parents)
        end
        if owner.kind.proc_literal_body?
          return valid_direct_proc_literal_body_owner?(owner_index, slot, current, parents)
        end
        return true if @exception_handler_owner.try(&.proc_body_expression_edge?(owner_index, slot)) == true
        return false unless admitted_expression_edge?(owner_index, slot, parents)

        current = owner_index
        steps += 1
      end
      false
    end

    private def admitted_expression_edge?(owner_index : Int32, slot : Int32, parents : Array(Int32)) : Bool
      owner = @nodes[owner_index]
      case owner.kind
      when .expressions_paren?, .nil_predicate?, .not?
        owner.children.size == 1 && slot == 0
      when .cast?
        owner.children.size == 2 && slot == 0
      when .expressions?
        valid_method_body_aggregate?(owner_index, slot, parents)
      when .block?
        proc_body_call_block_body_edge?(owner_index, slot, parents)
      when .call_with_block?
        proc_body_call_block_route?(owner_index) && owner.children.size == 2 && slot.in?(0, 1)
      when .and?
        owner.children.size == 2 && slot == 0
      when .ternary?
        owner.children.size == 3 && slot.in?(0, 1, 2)
      when .return?
        owner.children.size == 1 && slot == 0
      when .assign?
        owner.children.size == 2 && slot == 1
      when .if?, .unless?
        owner.children.size == 3 && slot == 0
      when .call?
        form = owner.call_form
        return false unless form
        if form.receiver?
          owner.children.size == 1 && slot == 0
        elsif form.parenthesized_direct?
          owner.children.size == 1 && slot == 0
        else
          false
        end
      else
        false
      end
    end

    private def proc_body_call_block_body_edge?(block_index : Int32, slot : Int32, parents : Array(Int32)) : Bool
      block = @nodes[block_index]
      return false unless block.children.size == 1 && slot == 0
      call_block_index = parents[block_index]?
      return false unless call_block_index && call_block_index >= 0 && proc_body_call_block_route?(call_block_index)
      call_block = @nodes[call_block_index]
      call_block.kind.call_with_block? && call_block.children.size == 2 && call_block.children[1] == block.ref
    end

    private def proc_body_call_block_route?(call_block_index : Int32) : Bool
      call_block_index >= 0 && call_block_index < @proc_body_call_block_routes.size &&
        @proc_body_call_block_routes[call_block_index]
    end

    private def valid_method_body_aggregate?(expression_index : Int32, slot : Int32, parents : Array(Int32)) : Bool
      expression = @nodes[expression_index]
      return false if expression.children.size < 2 || slot < 0 || slot >= expression.children.size

      method_body_index = parents[expression_index]?
      return false unless method_body_index && method_body_index >= 0
      method_body = @nodes[method_body_index]
      method_body.kind.method_body? && method_body.children.size == 1 &&
        method_body.children.first == expression.ref
    end

    private def valid_direct_method_body_owner?(body_index : Int32, body_slot : Int32, parents : Array(Int32)) : Bool
      body = @nodes[body_index]
      return false if body_slot < 0 || body_slot >= body.children.size

      method_index = parents[body_index]?
      return false unless method_index && method_index >= 0
      method = @nodes[method_index]
      return false unless method.kind.method_def? && method.children.last? == body.ref

      layout = SyntaxSourceLayout.new(@revision)
      receiver_free = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, layout)
        .valid?(method_index, parents, allow_visibility_wrapper: false)
      receiver_free || DirectSelfNominalMethodOwnerValidator.new(@nodes, layout).valid?(method_index, parents)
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
