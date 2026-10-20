module AdamasV2
  # Keeps the class-variable compound-write owner corridor separate from the
  # general tree validator. Callers validate refs, shapes, and unique parents
  # before asking this helper to admit a statement path.
  private class ClassVariableOpAssignmentOwnershipValidator
    FAILURE_MESSAGE = "ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor"

    def self.first_unadmitted_for_parser(
      nodes : Array(SyntaxNode),
      layout : SyntaxSourceLayout,
    ) : SyntaxNode?
      candidate_indices = [] of Int32
      nodes.each_with_index do |node, index|
        next unless node.kind.op_assign?
        target_ref = node.children.first?
        next unless target_ref && target_ref.index >= 0 && target_ref.index < nodes.size.to_i64 &&
                    nodes[target_ref.index.to_i32].kind.class_variable?

        candidate_indices << index.to_i32
      end
      return nil if candidate_indices.empty?

      # Parser preflight receives arena-generated refs with acyclic, unique
      # topology. Public SyntaxTree validation remains authoritative for those
      # invariants; this index only lets preflight return a typed refusal.
      parent_index = Array(Int32).new(nodes.size, -1)
      nodes.each_with_index do |node, parent|
        node.children.each do |child|
          child_index = child.index
          return nil unless child_index >= 0 && child_index < nodes.size.to_i64
          child_slot = child_index.to_i32
          return nil unless parent_index[child_slot] == -1

          parent_index[child_slot] = parent.to_i32
        end
      end

      facts = Array(VisibilityReceiverMethodOwnerFact?).new(nodes.size, nil)
      probe = new(nodes, parent_index, facts)
      visibility_validator = VisibilityReceiverMethodOwnershipValidator.new(nodes, layout)
      candidate_indices.each do |index|
        method_body_index = probe.method_body_for_op_assignment(index)
        next unless method_body_index
        method_index = parent_index[method_body_index.not_nil!]
        next unless method_index >= 0 && nodes[method_index].kind.method_def?
        member_index = parent_index[method_index]
        next unless member_index >= 0 && nodes[member_index].kind.visibility_modifier?
        receiver_ref = nodes[method_index].children.first?
        next unless receiver_ref && nodes[receiver_ref.index.to_i32].kind.method_self_receiver?
        next if facts[method_index]?

        facts[method_index] = visibility_validator.validate!(method_index, member_index, parent_index)
      end

      validator = new(nodes, parent_index, facts)
      candidate_indices.each do |index|
        node = nodes[index]
        return node unless validator.admitted?(index)
      end
      nil
    end

    def initialize(
      @nodes : Array(SyntaxNode),
      @parent_index : Array(Int32),
      @visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?),
    )
    end

    def validate!(node : SyntaxNode, index : Int32) : Nil
      reject_owner! unless admitted?(index)
    end

    def admitted?(index : Int32) : Bool
      return false unless index >= 0 && index < @nodes.size
      parent_index = @parent_index[index]
      if parent_index >= 0 && @nodes[parent_index].kind.nominal_body?
        body = @nodes[parent_index]
        owner_index = @parent_index[parent_index]
        return owner_index >= 0 && @nodes[owner_index].kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
          @nodes[owner_index].children.last? == body.ref
      end

      method_body_index = admitted_method_body_for_op_assignment(index)
      return false unless method_body_index
      valid_method_body_endpoint?(method_body_index.not_nil!)
    end

    def method_body_for_op_assignment(index : Int32) : Int32?
      admitted_method_body_for_op_assignment(index)
    end

    private def admitted_method_body_for_op_assignment(index : Int32) : Int32?
      statement_index = index
      loop do
        return nil unless admitted_statement_kind?(@nodes[statement_index])
        if method_body_index = method_body_for_statement(statement_index)
          return method_body_index
        end

        block_index = block_for_statement(statement_index)
        return nil unless block_index
        call_with_block_index = @parent_index[block_index.not_nil!]
        return nil unless call_with_block_index >= 0 && valid_call_block_owner?(call_with_block_index, block_index.not_nil!)

        # The Block belongs to this receiver call. Its owner must itself occupy
        # one admitted statement slot at the next enclosing block or method.
        statement_index = call_with_block_index
      end
    end

    private def method_body_for_statement(statement_index : Int32) : Int32?
      parent_index = @parent_index[statement_index]
      return nil if parent_index < 0
      parent = @nodes[parent_index]

      if parent.kind.method_body?
        return parent_index
      end

      if parent.kind.expressions?
        method_body_index = @parent_index[parent_index]
        return method_body_index if method_body_index >= 0 && @nodes[method_body_index].kind.method_body?
        return nil
      end

      return nil unless parent.kind.assign? && valid_local_rhs_assignment?(parent_index, statement_index)
      method_body_for_statement_container(@parent_index[parent_index])
    end

    private def method_body_for_statement_container(container_index : Int32) : Int32?
      return nil if container_index < 0
      container = @nodes[container_index]
      return container_index if container.kind.method_body?
      return nil unless container.kind.expressions?

      method_body_index = @parent_index[container_index]
      return method_body_index if method_body_index >= 0 && @nodes[method_body_index].kind.method_body?
      nil
    end

    private def block_for_statement(statement_index : Int32) : Int32?
      parent_index = @parent_index[statement_index]
      return nil if parent_index < 0
      parent = @nodes[parent_index]
      return parent_index if parent.kind.block?
      return nil unless parent.kind.assign? && valid_local_rhs_assignment?(parent_index, statement_index)

      block_index = @parent_index[parent_index]
      return block_index if block_index >= 0 && @nodes[block_index].kind.block?
      nil
    end

    private def valid_local_rhs_assignment?(assignment_index : Int32, value_index : Int32) : Bool
      assignment = @nodes[assignment_index]
      children = assignment.children
      children.size == 2 && children[1] == @nodes[value_index].ref &&
        @nodes[children[0].index.to_i32].kind.var?
    end

    private def valid_call_block_owner?(owner_index : Int32, block_index : Int32) : Bool
      owner = @nodes[owner_index]
      return false unless owner.kind.call_with_block?

      children = owner.children
      return false unless children.size == 2 && children[1] == @nodes[block_index].ref

      receiver = @nodes[children[0].index.to_i32]
      receiver.kind.call? && receiver.call_form.try(&.receiver?) == true
    end

    private def admitted_statement_kind?(node : SyntaxNode) : Bool
      node.kind.op_assign? || node.kind.call_with_block?
    end

    private def valid_method_body_endpoint?(method_body_index : Int32) : Bool
      method_body = @nodes[method_body_index]
      method_index = @parent_index[method_body_index]
      return false unless method_index >= 0 && @nodes[method_index].kind.method_def? &&
                          @nodes[method_index].children.last? == method_body.ref

      member_index = @parent_index[method_index]
      return false unless member_index >= 0
      member = @nodes[member_index]
      nominal_body_index = if member.kind.nominal_body?
                             member_index
                           elsif member.kind.visibility_modifier?
                             fact = @visibility_receiver_method_owner_facts[method_index]?
                             return false unless fact
                             fact = fact.not_nil!
                             body_index = @parent_index[member_index]
                             return false unless body_index >= 0 && @nodes[body_index].kind.nominal_body?
                             owner_index = @parent_index[body_index]
                             return false unless owner_index >= 0
                             return false unless fact.method_ref == @nodes[method_index].ref && fact.visibility_ref == member.ref &&
                                                 fact.nominal_body_ref == @nodes[body_index].ref &&
                                                 fact.nominal_owner_ref == @nodes[owner_index].ref
                             body_index
                           else
                             return false
                           end

      nominal_owner_index = @parent_index[nominal_body_index]
      nominal_body = @nodes[nominal_body_index]
      nominal_owner_index >= 0 && @nodes[nominal_owner_index].kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
        @nodes[nominal_owner_index].children.last? == nominal_body.ref
    end

    private def reject_owner! : NoReturn
      raise ArgumentError.new(FAILURE_MESSAGE)
    end
  end
end
