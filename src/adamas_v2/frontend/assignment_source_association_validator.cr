module AdamasV2
  # Rejects assignment forms when their published tree associates them more
  # tightly than the source grammar permits. Per-node shape/layout validation
  # has already authenticated each node's local source geometry.
  private class AssignmentSourceAssociationValidator
    FAILURE_PREFIX = "assignment source association:"

    def initialize(
      @nodes : Array(SyntaxNode),
      @parent_index : Array(Int32),
    )
    end

    def validate! : Nil
      child_slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each do |parent|
        parent.children.each_with_index do |child_ref, child_index|
          child_slots[child_ref.index.to_i32] = child_index.to_i32
        end
      end

      @nodes.each_with_index do |node, index|
        if node.kind == SyntaxNodeKind::DiscardTarget
          validate_discard_target_association!(index.to_i32, child_slots)
        end
        next unless assignment_form?(node)

        validate_direct_association!(index.to_i32, child_slots)
      end
    end

    private def validate_discard_target_association!(target_index : Int32, child_slots : Array(Int32)) : Nil
      parent_index = @parent_index[target_index]?
      reject!("DiscardTarget must be owned by an assignment target slot") unless parent_index && parent_index >= 0

      parent = @nodes[parent_index]
      slot = child_slots[target_index]
      if parent.kind.assign?
        reject!("DiscardTarget may occupy only the scalar Assign target slot") unless slot == 0 && parent.children.size == 2
      elsif parent.kind.multi_assign?
        layout = parent.multi_assignment_layout
        reject!("DiscardTarget may occupy only a declared MultiAssign target slot") unless layout && slot >= 0 && slot < layout.target_count
      else
        reject!("DiscardTarget cannot occur outside an assignment target slot")
      end
    end

    private def validate_direct_association!(assignment_index : Int32, child_slots : Array(Int32)) : Nil
      parent_index = @parent_index[assignment_index]
      return if parent_index < 0

      parent = @nodes[parent_index]
      slot = child_slots[assignment_index]
      reject!("assignment node is missing from its indexed parent") if slot < 0

      # Explicit grouping is the source-authenticated association barrier.
      return if parent.kind.expressions_paren? && slot == 0

      if dedicated_postfix_kind?(parent.kind) && slot == 0
        reject!("assignment cannot be a dedicated postfix receiver without grouping")
      end

      if parent.kind.assign? || parent.kind.op_assign?
        return if slot == 1
        reject!("assignment cannot occupy another assignment target")
      end

      if parent.kind.call?
        form = parent.call_form
        reject!("assignment cannot be a tighter operator operand") if form.try(&.operator?) == true

        if parent.receiver_argument_child_role?(slot)
          if slot == 0
            if form.try(&.index_read?) == true || form.try(&.index_read_safe?) == true
              reject!("assignment cannot be an index-read receiver without grouping")
            elsif form.try(&.index_write?) == true
              reject!("assignment cannot be an index-write receiver without grouping")
            else
              reject!("assignment cannot be a postfix receiver without grouping")
            end
          end
          return
        end

        # Ordinary positional, named, command, and shorthand-prefix arguments
        # are delimited expression positions.
        return
      end

      if parent.kind.and? || parent.kind.or? || parent.kind.not? || parent.kind.ternary?
        reject!("assignment cannot be a tighter logical or ternary operand")
      end

      # The tree validator has already authenticated this node's exact local
      # spans and shape. All other direct slots are statement/control/value
      # boundaries and remain owner-independent.
      return
    end

    private def assignment_form?(node : SyntaxNode) : Bool
      node.kind.assign? || node.kind.op_assign? ||
        (node.kind.call? && node.call_form.try(&.index_write?) == true)
    end

    private def dedicated_postfix_kind?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast,
        SyntaxNodeKind::Cast, SyntaxNodeKind::ReadInstanceVar, SyntaxNodeKind::IsAPredicate)
    end

    private def reject!(detail : String) : NoReturn
      raise ArgumentError.new("#{FAILURE_PREFIX} #{detail}")
    end
  end
end
