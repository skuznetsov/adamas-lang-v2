require "set"

module AdamasV2
  # Seals the source-first If/elsif facts only after every pre-existing owner
  # validator has accepted the complete tree. The source index is byte-only;
  # this class reconciles its facts with exact immutable nodes and parent slots.
  private class IfChainOwnershipValidator
    END_MESSAGE = "if/elsif chain end span must match the source-authenticated final end"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @index : IfChainSourceIndex
    @layout : SyntaxSourceLayout
    @if_nodes_by_start : Hash(Int64, Array(SyntaxNode))

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @index : IfChainSourceIndex,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @if_nodes_by_start = Hash(Int64, Array(SyntaxNode)).new do |nodes, start_byte|
        nodes[start_byte] = [] of SyntaxNode
      end
      @nodes.each do |node|
        @if_nodes_by_start[node.span.start_byte] << node if node.kind.if?
      end
    end

    def validate_ownership! : Set(NodeRef)
      sealed = Set(NodeRef).new
      validate_markers!

      @index.controls.each do |control|
        members = control.members
        member_nodes = members.map { |member| validate_member!(control, member) }
        validate_links!(control, members, member_nodes)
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
      condition_end = expression_consumed_end(condition)
      then_body_end = expression_consumed_end(then_body)
      branch_marker = if member.outgoing?
                        member.outgoing_marker_start_byte
                      elsif member.explicit_else?
                        member.final_else_marker_start_byte
                      else
                        control.end_start_byte
                      end
      marker_start = branch_marker || raise ArgumentError.new("If chain member has no source branch boundary")

      unless condition_end && condition.span.end_byte <= condition_end && condition_end <= then_body.span.start_byte &&
             @layout.skip_complete_control_separators(condition_end, then_body.span.start_byte) == then_body.span.start_byte &&
             has_actual_control_separator?(condition_end, then_body.span.start_byte)
        raise ArgumentError.new("If chain condition requires a source-owned separator before its body")
      end

      if then_body.kind.nop?
        unless then_body.children.empty? && then_body.span.start_byte == marker_start && then_body.span.end_byte == marker_start
          raise ArgumentError.new("empty If chain body must be anchored at its following source marker")
        end
        # The condition-to-marker gap is the required separator. The
        # zero-width Nop touches the marker and owns no second gap.
      else
        unless then_body_end && then_body.span.end_byte <= then_body_end && then_body_end <= marker_start &&
               @layout.skip_complete_control_separators(then_body_end, marker_start) == marker_start &&
               has_actual_control_separator?(then_body_end, marker_start)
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

      else_body_end = expression_consumed_end(else_body)
      unless else_body_end && else_body.span.end_byte <= else_body_end && else_body_end <= control.end_start_byte &&
             @layout.skip_complete_control_separators(else_body_end, control.end_start_byte) == control.end_start_byte
        raise ArgumentError.new("If chain terminal body must end before its source-authenticated end")
      end

      if member.explicit_else?
        else_start = member.final_else_marker_start_byte.not_nil!
        else_end = member.final_else_marker_end_byte.not_nil!
        unless @layout.keyword_matches_at?(else_start, "else") &&
               else_end == else_start + "else".bytesize.to_i64 &&
               else_end <= else_body.span.start_byte &&
               @layout.skip_complete_control_separators(else_end, else_body.span.start_byte) == else_body.span.start_byte
          raise ArgumentError.new("If chain else body requires its source-owned else marker and separator")
        end
        if else_body.kind.nop?
          unless else_body.children.empty? &&
                 else_body.span.start_byte == control.end_start_byte &&
                 else_body.span.end_byte == control.end_start_byte
            raise ArgumentError.new("empty If chain else body must be an end-anchored Nop after a source separator")
          end
        else
          unless else_body.span.start_byte < else_body.span.end_byte &&
                 has_actual_control_separator?(else_body_end, control.end_start_byte)
            raise ArgumentError.new("If chain else body requires a nonempty source-authenticated body and separator")
          end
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
          unless then_body_end && has_actual_control_separator?(then_body_end, control.end_start_byte)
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

    private def expression_consumed_end(node : SyntaxNode) : Int64?
      consumed_end = @layout.expression_consumed_end(node, @nodes)
      return nil unless consumed_end && node.span.end_byte <= consumed_end && consumed_end <= @revision.byte_size
      consumed_end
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
  end
end
