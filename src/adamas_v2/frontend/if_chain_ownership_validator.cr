require "set"

module AdamasV2
  # Seals the source-first If/elsif facts only after every pre-existing owner
  # validator has accepted the complete tree. The source index is byte-only;
  # this class reconciles its facts with exact immutable nodes and parent slots.
  private class IfChainOwnershipValidator
    OWNER_MESSAGE = "if/elsif chain must be owned by an admitted method statement body"
    END_MESSAGE   = "if/elsif chain end span must match the source-authenticated final end"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @index : IfChainSourceIndex
    @layout : SyntaxSourceLayout
    @if_nodes_by_start : Hash(Int64, Array(SyntaxNode))
    @visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?)

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @index : IfChainSourceIndex,
      @visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?),
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @if_nodes_by_start = Hash(Int64, Array(SyntaxNode)).new do |nodes, start_byte|
        nodes[start_byte] = [] of SyntaxNode
      end
      @nodes.each do |node|
        @if_nodes_by_start[node.span.start_byte] << node if node.kind.if?
      end
    end

    def validate_ownership!(parents : Array(Int32)) : Set(NodeRef)
      sealed = Set(NodeRef).new
      validate_markers!

      @index.controls.each do |control|
        members = control.members
        member_nodes = members.map { |member| validate_member!(control, member) }
        validate_links!(control, members, member_nodes)
        validate_admitted_owner!(member_nodes.first, parents)
        member_nodes.each { |node| sealed << node.ref }
      end

      validate_unbacked_shared_end_edges!(sealed)
      sealed
    end

    private def validate_markers! : Nil
      @index.markers.each do |marker|
        control = @index.control_for_marker(marker.start_byte)
        unless control && marker.owner_if_start_byte == control.start_byte &&
               control.marker_at(marker.start_byte)
          raise ArgumentError.new("source elsif marker must belong to one complete source If chain")
        end
      end
    end

    private def validate_member!(control : IfChainSourceControl, member : IfChainSourceMember) : SyntaxNode
      candidates = @if_nodes_by_start[member.start_byte]?
      unless candidates && candidates.size == 1
        raise ArgumentError.new("source If chain member must identify one candidate If node")
      end
      candidate = candidates.first
      children = resolved_children(candidate)

      unless candidate.span.start_byte == member.start_byte &&
             candidate.span.end_byte == control.end_end_byte &&
             exact_end_span?(candidate.end_span, control.end_start_byte, control.end_end_byte)
        raise ArgumentError.new(END_MESSAGE)
      end
      unless children.size == 3 && candidate.name.nil? && candidate.value.nil? &&
             candidate.call_form.nil? && candidate.name_span.nil? &&
             !candidate.path_is_absolute && !candidate.is_struct && !candidate.is_abstract &&
             candidate.visibility.nil? && candidate.integer_literal.nil? &&
             candidate.header_span.nil? && candidate.block_parameters.empty?
        raise ArgumentError.new("If requires condition, then, and else slots without unrelated metadata")
      end

      expected_keyword = member.root? ? "if" : "elsif"
      unless @layout.keyword_matches_at?(member.start_byte, expected_keyword) &&
             member.keyword_end_byte == member.start_byte + expected_keyword.bytesize.to_i64 &&
             @layout.skip_complete_syntax_trivia(member.keyword_end_byte, children[0].span.start_byte) == children[0].span.start_byte
        raise ArgumentError.new("If chain member must begin at its source-authenticated keyword")
      end

      validate_member_body_layout!(control, member, children)
      candidate
    end

    private def validate_member_body_layout!(
      control : IfChainSourceControl,
      member : IfChainSourceMember,
      children : Array(SyntaxNode),
    ) : Nil
      condition = children[0]
      then_body = children[1]
      else_body = children[2]
      branch_marker = if member.outgoing?
                        member.outgoing_marker_start_byte
                      elsif member.explicit_else?
                        member.final_else_marker_start_byte
                      else
                        control.end_start_byte
                      end
      marker_start = branch_marker || raise ArgumentError.new("If chain member has no source branch boundary")

      unless condition.span.end_byte <= then_body.span.start_byte &&
             @layout.skip_complete_control_separators(condition.span.end_byte, then_body.span.start_byte) == then_body.span.start_byte &&
             has_actual_control_separator?(condition.span.end_byte, then_body.span.start_byte)
        raise ArgumentError.new("If chain condition requires a source-owned separator before its body")
      end

      if then_body.kind.nop?
        unless then_body.children.empty? && then_body.span.start_byte == marker_start && then_body.span.end_byte == marker_start
          raise ArgumentError.new("empty If chain body must be anchored at its following source marker")
        end
        # The condition-to-marker gap is the required separator. The
        # zero-width Nop touches the marker and owns no second gap.
      else
        unless then_body.span.end_byte <= marker_start &&
               @layout.skip_complete_control_separators(then_body.span.end_byte, marker_start) == marker_start &&
               has_actual_control_separator?(then_body.span.end_byte, marker_start)
          raise ArgumentError.new("If chain body requires a source-owned separator before its marker")
        end
      end

      if member.outgoing?
        expected_start = member.outgoing_marker_start_byte.not_nil!
        following_candidates = @if_nodes_by_start[expected_start]?
        following = following_candidates.try(&.first?)
        unless following && else_body.ref == following.ref &&
               following.end_span && following.end_span.try(&.start_byte) == control.end_start_byte &&
               following.end_span.try(&.end_byte) == control.end_end_byte
          raise ArgumentError.new("If chain must link directly to the next source elsif member")
        end
        return
      end

      unless else_body.span.end_byte <= control.end_start_byte &&
             @layout.skip_complete_control_separators(else_body.span.end_byte, control.end_start_byte) == control.end_start_byte
        raise ArgumentError.new("If chain terminal body must end before its source-authenticated end")
      end

      if member.explicit_else?
        else_start = member.final_else_marker_start_byte.not_nil!
        else_end = member.final_else_marker_end_byte.not_nil!
        unless @layout.keyword_matches_at?(else_start, "else") &&
               else_end == else_start + "else".bytesize.to_i64 &&
               else_body.span.start_byte < else_body.span.end_byte &&
               else_end <= else_body.span.start_byte &&
               @layout.skip_complete_control_separators(else_end, else_body.span.start_byte) == else_body.span.start_byte &&
               has_actual_control_separator?(else_end, else_body.span.start_byte) &&
               has_actual_control_separator?(else_body.span.end_byte, control.end_start_byte)
          raise ArgumentError.new("If chain else body requires its source-owned else marker and separators")
        end
      else
        unless else_body.kind.nop? && else_body.children.empty? &&
               else_body.span.start_byte == control.end_start_byte &&
               else_body.span.end_byte == control.end_start_byte
          raise ArgumentError.new("If chain without a final else requires an end-anchored Nop")
        end
        if then_body.kind.nop?
          # Empty terminal body has already required a separator from its
          # condition and is anchored directly at the matching end.
        else
          unless has_actual_control_separator?(then_body.span.end_byte, control.end_start_byte)
            raise ArgumentError.new("If chain body requires a source-owned separator before end")
          end
        end
      end
    end

    private def validate_links!(
      control : IfChainSourceControl,
      members : Array(IfChainSourceMember),
      nodes : Array(SyntaxNode),
    ) : Nil
      members.each_with_index do |member, index|
        next unless member.outgoing?

        following_member = members[index + 1]?
        following_node = nodes[index + 1]?
        unless following_member && following_node &&
               following_member.start_byte == member.outgoing_marker_start_byte &&
               following_member.incoming_marker_start_byte == member.outgoing_marker_start_byte &&
               member.end_start_byte == control.end_start_byte &&
               member.end_end_byte == control.end_end_byte &&
               following_member.end_start_byte == control.end_start_byte &&
               following_member.end_end_byte == control.end_end_byte &&
               nodes[index].children[2]? == following_node.ref
          raise ArgumentError.new("If chain child slot 2 must be the next source-authenticated elsif member")
        end
      end
    end

    private def validate_admitted_owner!(root_member : SyntaxNode, parents : Array(Int32)) : Nil
      current_index = root_member.ref.index.to_i32
      reached_case_arm = false
      reached_callback = false
      remaining = @nodes.size

      while remaining > 0
        remaining -= 1
        parent_index = parents[current_index]?
        return owner_refusal unless parent_index && parent_index >= 0
        parent = @nodes[parent_index]?
        return owner_refusal unless parent
        child_slot = parent.children.index(@nodes[current_index].ref)
        return owner_refusal unless child_slot && child_slot >= 0

        if parent.kind.expressions?
          return owner_refusal unless parent.children.size >= 2
          current_index = parent_index
          next
        end

        if parent.kind.if? || parent.kind.unless?
          children = resolved_children(parent)
          allowed = child_slot == 1 ||
                    (child_slot == 2 && (explicit_else_body?(parent, children) ||
                                         source_linked_chain_child?(parent, @nodes[current_index])))
          return owner_refusal unless allowed
          current_index = parent_index
          next
        end

        if parent.kind.while?
          return owner_refusal unless child_slot == 1
          current_index = parent_index
          next
        end

        if parent.kind.when_body? || parent.kind.else_arm?
          return owner_refusal unless parent.children.includes?(@nodes[current_index].ref)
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
          return owner_refusal unless child_slot >= 0
          call_block_index = parent_index_of(parent_index, parents)
          return owner_refusal unless call_block_index && call_block_index >= 0
          call_block = @nodes[call_block_index]?
          return owner_refusal unless call_block && call_block.kind.call_with_block? &&
                                      call_block.children.size == 2 && call_block.children[1]? == parent.ref

          # A callback Block is only a local corridor edge. Receiver callback
          # ownership can otherwise be accepted under an expression or
          # function root, so continue the whole-tree ancestry walk from its
          # CallWithBlock until an admitted MethodBody/MethodDef host is proved.
          current_index = call_block_index
          reached_callback = true
          next
        end

        if parent.kind.method_body?
          return owner_refusal unless parent.children.size == 1 && child_slot == 0
          method_index = parent_index_of(parent_index, parents)
          return owner_refusal unless method_index && valid_method_host?(method_index, parents, reached_case_arm, reached_callback)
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
      reached_callback : Bool,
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
                          @nodes[method.children[2].index.to_i32].kind.method_body?

      # Receiver-bearing MethodDefs have already passed the whole-tree owner
      # and signature checks. Re-authenticate their nominal owner here so a
      # receiver callback cannot borrow an otherwise-valid chain corridor.
      return false unless authenticated_direct_self_host?(method_index, method, parents)

      # The typed-self Case route is narrower than ordinary/callback method
      # ownership and keeps its existing Case-specific signature policy.
      if reached_case_arm
        return DirectSelfNominalMethodOwnerValidator.new(@nodes, @layout).valid_for_case?(method_index, parents)
      end

      # The callback ancestry reached this point only after crossing the
      # validated Block -> CallWithBlock child-1 corridor above.
      return true if reached_callback

      true
    end

    private def authenticated_direct_self_host?(method_index : Int32, method : SyntaxNode, parents : Array(Int32)) : Bool
      method_parent_index = parent_index_of(method_index, parents)
      return false unless method_parent_index
      if method_parent_index >= 0
        wrapper = @nodes[method_parent_index]?
        if wrapper && wrapper.kind.visibility_modifier?
          fact = @visibility_receiver_method_owner_facts[method_index]?
          return false unless fact && fact.method_ref == method.ref && fact.visibility_ref == wrapper.ref
          body_index = method.children[2].index.to_i32
          body = @nodes[body_index]?
          return false unless body && body.kind.method_body? && body.ref == method.children[2] &&
                              parents[body_index]? == method_index
          nominal_body_index = parent_index_of(method_parent_index, parents)
          return false unless nominal_body_index && nominal_body_index >= 0 &&
                              fact.nominal_body_ref == @nodes[nominal_body_index].ref
          owner_index = parent_index_of(nominal_body_index, parents)
          return false unless owner_index && owner_index >= 0 && fact.nominal_owner_ref == @nodes[owner_index].ref
          return true
        end
      end

      !DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parents).nil?
    end

    private def explicit_else_body?(parent : SyntaxNode, children : Array(SyntaxNode)) : Bool
      return false unless children.size == 3 && parent.end_span

      if member = @index.member_at(parent.span.start_byte)
        return member.terminal? && member.explicit_else? && children[2].kind != SyntaxNodeKind::Nop
      end

      children[2].kind != SyntaxNodeKind::Nop
    end

    private def source_linked_chain_child?(previous : SyntaxNode, current : SyntaxNode) : Bool
      return false unless previous.kind.if? && current.kind.if?

      previous_member = @index.member_at(previous.span.start_byte)
      current_member = @index.member_at(current.span.start_byte)
      return false unless previous_member && current_member && previous_member.outgoing?

      previous_candidates = @if_nodes_by_start[previous_member.start_byte]?
      current_candidates = @if_nodes_by_start[current_member.start_byte]?
      return false unless previous_candidates && previous_candidates.size == 1 && previous_candidates.first.ref == previous.ref
      return false unless current_candidates && current_candidates.size == 1 && current_candidates.first.ref == current.ref

      marker_start = previous_member.outgoing_marker_start_byte
      return false unless marker_start && marker_start == current.span.start_byte &&
                          current_member.incoming_marker_start_byte == marker_start &&
                          previous_member.control_start_byte == current_member.control_start_byte

      control = @index.control_at(previous_member.control_start_byte)
      return false unless control &&
                          previous_member.end_start_byte == control.end_start_byte &&
                          previous_member.end_end_byte == control.end_end_byte &&
                          current_member.end_start_byte == control.end_start_byte &&
                          current_member.end_end_byte == control.end_end_byte

      previous.span.end_byte == control.end_end_byte &&
        exact_end_span?(previous.end_span, control.end_start_byte, control.end_end_byte) &&
        current.span.end_byte == control.end_end_byte &&
        exact_end_span?(current.end_span, control.end_start_byte, control.end_end_byte)
    end

    private def validate_unbacked_shared_end_edges!(sealed : Set(NodeRef)) : Nil
      @nodes.each do |node|
        next unless node.kind.if? && !sealed.includes?(node.ref)
        next unless child = node.children[2]?
        following = @nodes[child.index.to_i32]?
        next unless following && following.kind.if?
        next unless exact_shared_end?(node, following)

        member = @index.member_at(node.span.start_byte)
        unless member && member.outgoing? && member.outgoing_marker_start_byte == following.span.start_byte
          raise ArgumentError.new("If child slot 2 cannot claim a shared end without a source-authenticated elsif marker")
        end
      end
    end

    private def exact_shared_end?(left : SyntaxNode, right : SyntaxNode) : Bool
      left_end = left.end_span
      right_end = right.end_span
      return false unless left_end
      return false unless right_end

      left_end.start_byte == right_end.start_byte &&
        left_end.end_byte == right_end.end_byte && left.span.end_byte == right.span.end_byte
    end

    private def exact_end_span?(span : SourceSpan?, start_byte : Int64, end_byte : Int64) : Bool
      return false unless span

      span.start_byte == start_byte && span.end_byte == end_byte
    end

    private def has_actual_control_separator?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte < 0 || start_byte >= end_byte || end_byte > @revision.byte_size

      cursor = start_byte
      while cursor < end_byte
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8
          cursor += 1
        when 0x0a_u8, 0x3b_u8
          return true
        when 0x0d_u8
          return cursor + 1 < end_byte && @revision.byte_at(cursor + 1) == 0x0a_u8
        when 0x23_u8
          cursor += 1
          while cursor < end_byte && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
          return true if cursor < end_byte
        else
          return false
        end
      end
      false
    end

    private def resolved_children(node : SyntaxNode) : Array(SyntaxNode)
      node.children.map { |ref| @nodes[ref.index.to_i32] }
    end

    private def parent_index_of(index : Int32, parents : Array(Int32)) : Int32?
      parents[index]?
    end

    private def owner_refusal : NoReturn
      raise ArgumentError.new(OWNER_MESSAGE)
    end
  end
end
