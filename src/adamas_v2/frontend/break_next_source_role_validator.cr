module AdamasV2
  # Enforces the two source roles that Crystal assigns to void transfer
  # expressions: direct-value positions reject a bare Break/Next node, while
  # no-control entry positions reject any expression whose authored prefix is
  # Break/Next. Grouped expressions remain a grammar boundary because their
  # source begins with `(`.
  private class BreakNextSourceRoleValidator
    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @layout : SyntaxSourceLayout,
    )
    end

    def validate_ownership!(_parent_index : Array(Int32)) : Nil
      @nodes.each do |parent|
        children = resolved_children(parent)
        children.each_with_index do |child, index|
          if no_control_entry_slot?(parent, children, index) && source_leads_with_transfer?(child)
            raise ArgumentError.new("Break/Next cannot begin a source-authenticated value-required expression")
          end

          if direct_void_value_slot?(parent, children, index) && direct_transfer?(child)
            raise ArgumentError.new("Break/Next cannot be used as a direct value in this source-authenticated slot")
          end
        end
      end
    end

    private def resolved_children(node : SyntaxNode) : Array(SyntaxNode)
      node.children.map do |ref|
        child = @nodes[ref.index.to_i32]?
        raise ArgumentError.new("Break/Next role validation requires resolved child refs") unless child && child.ref == ref
        child
      end
    end

    private def no_control_entry_slot?(parent : SyntaxNode, children : Array(SyntaxNode), index : Int32) : Bool
      case parent.kind
      when .call?
        no_control_call_slot?(parent, children, index)
      when .assign?, .op_assign?
        index == 1
      when .typed_local_declaration?, .type_declaration?
        index == 2
      when .multi_assign?
        if target_count = parent.multi_assignment_layout.try(&.target_count)
          index >= target_count
        else
          false
        end
      when .named_argument?, .return?, .break?, .next?
        index == 0
      when .not?
        index == 0
      when .if?, .unless?, .while?, .until?
        index == 0
      when .case?
        index == 0 && !children[index].kind.nop?
      when .when_header?
        true
      when .range_literal?
        index == 1 && !children[index].kind.nop?
      when .array_literal?, .nonempty_array_literal?, .tuple_literal?
        true
      when .nonempty_hash_literal?
        index.even?
      else
        false
      end
    end

    private def no_control_call_slot?(parent : SyntaxNode, children : Array(SyntaxNode), index : Int32) : Bool
      form = parent.call_form
      return false unless form

      if form.operator?
        # A direct transfer is a valid RHS to ordinary binary operators; the
        # source-role rule applies only to the unary operand, while binary LHS
        # is governed by the direct-value rule below.
        return children.size == 1 && index == 0
      end

      if form.index_read? || form.index_read_safe?
        return index > 0
      elsif form.index_write?
        return index > 0
      elsif form.receiver? || form.receiver_parenthesized? ||
            form.receiver_parenthesized_shorthand? || form.receiver_parenthesized_shorthand_with_arguments?
        return index > 0
      end

      form.parenthesized_direct? || form.parenthesized_direct_shorthand? ||
        form.implicit_arguments? || form.nominal_property?
    end

    private def direct_void_value_slot?(parent : SyntaxNode, children : Array(SyntaxNode), index : Int32) : Bool
      case parent.kind
      when .call?
        direct_void_call_slot?(parent, children, index)
      when .and?, .or?, .ternary?
        index == 0
      when .range_literal?
        index == 0 && !children[index].kind.nop?
      when .not?, .read_instance_var?, .nil_predicate?, .nilable_cast?, .cast?, .is_a_predicate?
        index == 0
      else
        false
      end
    end

    private def direct_void_call_slot?(parent : SyntaxNode, children : Array(SyntaxNode), index : Int32) : Bool
      form = parent.call_form
      return false unless form

      if form.operator?
        return index == 0 && children.size.in?(1, 2) &&
          !@layout.valid_signed_transfer_binary_call?(parent, children, @nodes)
      end

      (form.receiver? || form.receiver_parenthesized? || form.receiver_parenthesized_shorthand? ||
        form.receiver_parenthesized_shorthand_with_arguments? || form.index_read? || form.index_read_safe? ||
        form.index_write?) && index == 0
    end

    private def direct_transfer?(node : SyntaxNode) : Bool
      node.kind.break? || node.kind.next?
    end

    private def source_leads_with_transfer?(node : SyntaxNode) : Bool
      # The NamedArgument node starts at its label; its value child is checked
      # independently below, so break: and next: remain valid argument names.
      return false if node.kind.named_argument?

      @layout.keyword_matches_at?(node.span.start_byte, "break") ||
        @layout.keyword_matches_at?(node.span.start_byte, "next")
    end
  end
end
