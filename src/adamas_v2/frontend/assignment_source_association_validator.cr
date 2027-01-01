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

        if property_write_form?(node)
          validate_property_assignment_association!(index.to_i32, child_slots, "property write")
        elsif receiver_property_compound_assignment_form?(node)
          validate_property_assignment_association!(index.to_i32, child_slots, "receiver property compound assignment")
        else
          validate_direct_association!(index.to_i32, child_slots)
        end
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
      elsif parent.kind.out_argument?
        reject!("DiscardTarget may occupy only the target slot of an out argument") unless slot == 0 && parent.children.size == 1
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

      if property_write_form?(parent)
        return if slot == 1
        reject!("assignment cannot be a property-write receiver without grouping")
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

    private def validate_property_assignment_association!(assignment_index : Int32, child_slots : Array(Int32), assignment_label : String) : Nil
      parent_index = @parent_index[assignment_index]?
      return unless parent_index && parent_index >= 0

      slot = child_slots[assignment_index]
      reject!("#{assignment_label} is missing from its indexed parent") if slot < 0
      validate_property_assignment_ancestry!(parent_index, slot, child_slots, assignment_label)
    end

    # Property setters and receiver-property compound assignments are parsed
    # at receiver-postfix precedence and consume their complete RHS. They may
    # therefore be the right operand of a surrounding operator, but a later
    # left-associated operator cannot consume that subtree as its left
    # operand. Follow only ungrouped operator/logical/property-write parents;
    # delimiters terminate the association corridor.
    private def validate_property_assignment_ancestry!(
      first_parent_index : Int32,
      first_slot : Int32,
      child_slots : Array(Int32),
      assignment_label : String,
    ) : Nil
      parent_index = first_parent_index
      slot = first_slot

      loop do
        parent = @nodes[parent_index]

        if parent.kind.expressions_paren?
          return if slot == 0
          reject!("grouped #{assignment_label} is not in the expression slot")
        end

        if dedicated_postfix_kind?(parent.kind) && slot == 0
          reject!("#{assignment_label} cannot be a dedicated postfix receiver without grouping")
        end

        if parent.kind.call? && parent.call_form.try(&.property_write?) == true
          if slot != 1
            message = if assignment_label == "property write"
                        "property write cannot be another setter's receiver without grouping"
                      else
                        "#{assignment_label} cannot be a property-setter receiver without grouping"
                      end
            reject!(message)
          end
        elsif parent.kind.call? && parent.call_form.try(&.operator?) == true
          child_count = parent.children.size
          if child_count == 1
            reject!("#{assignment_label} cannot occupy a unary operator's operand slot") unless slot == 0
          elsif child_count == 2
            reject!("#{assignment_label} must remain the right operand of a following binary operator") unless slot == 1
          else
            reject!("#{assignment_label} cannot occupy an unsupported operator shape")
          end
        elsif parent.kind.and? || parent.kind.or?
          reject!("#{assignment_label} must remain the right operand of a following logical operator") unless slot == 1
        elsif parent.kind.not?
          reject!("#{assignment_label} is missing from the logical negation operand") unless slot == 0
        elsif parent.kind.ternary?
          return if slot == 1 || slot == 2
          reject!("#{assignment_label} cannot be a ternary condition without grouping")
        elsif parent.kind.assign? || parent.kind.op_assign?
          return if slot == 1
          reject!("#{assignment_label} cannot occupy another assignment target")
        elsif parent.kind.call? && parent.receiver_argument_child_role?(slot)
          if slot == 0
            reject!("#{assignment_label} cannot be a postfix receiver without grouping")
          end
          return
        else
          # Calls with delimited arguments, control/value owners, and statement
          # boundaries end the ungrouped operator-association corridor.
          return
        end

        next_parent_index = @parent_index[parent_index]?
        return unless next_parent_index && next_parent_index >= 0
        next_slot = child_slots[parent_index]?
        unless next_slot && next_slot >= 0
          message = if assignment_label == "property write"
                      "property-write ancestry is missing from its indexed parent"
                    else
                      "property-assignment ancestry is missing from its indexed parent"
                    end
          reject!(message)
        end
        parent_index = next_parent_index
        slot = next_slot
      end
    end

    private def assignment_form?(node : SyntaxNode) : Bool
      node.kind.assign? || node.kind.op_assign? ||
        (node.kind.call? && (node.call_form.try(&.index_write?) == true || property_write_form?(node)))
    end

    private def property_write_form?(node : SyntaxNode) : Bool
      node.kind.call? && node.call_form.try(&.property_write?) == true
    end

    private def receiver_property_compound_assignment_form?(node : SyntaxNode) : Bool
      return false unless node.kind.op_assign? && node.children.size == 2

      target_ref = node.children.first?
      return false unless target_ref

      target = @nodes[target_ref.index.to_i32]?
      target.try { |candidate| candidate.kind.call? && candidate.call_form.try(&.receiver?) == true && candidate.children.size == 1 } == true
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
