module AdamasV2
  # Owns local source-shape laws and the cross-node Case statement-slot fence.
  private class CaseWhenOwnershipValidator
    @if_chain_source_index : IfChainSourceIndex?
    @named_call_source_index : NamedCallArgumentsSourceIndex?
    @if_nodes_by_start : Hash(Int64, Array(SyntaxNode))

    def initialize(
      @revision : SourceRevision,
      @if_chain_source_index : IfChainSourceIndex? = nil,
      @named_call_source_index : NamedCallArgumentsSourceIndex? = nil,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @if_nodes_by_start = Hash(Int64, Array(SyntaxNode)).new do |nodes, start_byte|
        nodes[start_byte] = [] of SyntaxNode
      end
    end

    def validate_shape!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      case node.kind
      when .case?
        validate_case!(node, children)
      when .when_arm?
        validate_when_arm!(node, children)
      when .when_header?
        validate_when_header!(node, children)
      when .when_body?
        validate_statement_body!(node, children, "WhenBody")
      when .else_arm?
        validate_else_arm!(node, children)
      else
        raise ArgumentError.new("unexpected node in Case/When validator")
      end
    end

    def validate_ownership!(nodes : Array(SyntaxNode), parent_index : Array(Int32)) : Nil
      @if_nodes_by_start.clear
      nodes.each do |node|
        @if_nodes_by_start[node.span.start_byte] << node if node.kind.if?
      end

      nodes.each_with_index do |node, index|
        case node.kind
        when .case?
          validate_statement_owner!(index, nodes, parent_index, false)
          validate_case_subject_call_blocks!(node, nodes)
        when .when_arm?
          parent = parent_node(index, nodes, parent_index)
          unless parent && parent.kind.case? && parent.children[1..].any? { |child| child == node.ref }
            raise ArgumentError.new("WhenArm must be an ordered direct child of Case")
          end
        when .when_header?
          parent = parent_node(index, nodes, parent_index)
          unless parent && parent.kind.when_arm? && parent.children.first? == node.ref
            raise ArgumentError.new("WhenHeader must be child slot 0 of WhenArm")
          end
        when .when_body?
          parent = parent_node(index, nodes, parent_index)
          unless parent && parent.kind.when_arm? && parent.children[1]? == node.ref
            raise ArgumentError.new("WhenBody must be child slot 1 of WhenArm")
          end
        when .else_arm?
          parent = parent_node(index, nodes, parent_index)
          unless parent && parent.kind.case? && parent.children.last? == node.ref
            raise ArgumentError.new("ElseArm must be the optional final Case child")
          end
        when .when_implicit_receiver?
          validate_when_implicit_receiver_owner!(index, nodes, parent_index)
        end
      end
    end

    private def validate_when_implicit_receiver_owner!(
      index : Int32,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
    ) : Nil
      marker = nodes[index]
      call = parent_node(index, nodes, parent_index)
      unless call && call.kind.call? && call.children.first? == marker.ref &&
             call.call_form.try { |form| form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized) } == true
        raise ArgumentError.new("WhenImplicitReceiver must be child slot 0 of its root receiver Call")
      end

      call_index = call.ref.index.to_i32
      header = parent_node(call_index, nodes, parent_index)
      unless header && header.kind.when_header? && header.children.includes?(call.ref)
        raise ArgumentError.new("When implicit receiver Call must be a direct WhenHeader condition")
      end

      header_index = header.ref.index.to_i32
      arm = parent_node(header_index, nodes, parent_index)
      unless arm && arm.kind.when_arm? && arm.children.first? == header.ref
        raise ArgumentError.new("WhenHeader must remain child slot 0 of the owning WhenArm")
      end

      arm_index = arm.ref.index.to_i32
      owner_case = parent_node(arm_index, nodes, parent_index)
      subject = owner_case.try { |candidate| candidate.children.first?.try { |ref| nodes[ref.index.to_i32]? } }
      unless owner_case && owner_case.kind.case? && subject && case_subject_node?(subject.kind) &&
             owner_case.children[1..].includes?(arm.ref)
        raise ArgumentError.new("When implicit receiver must belong to an arm of a subject-bearing Case")
      end
    end

    private def validate_case!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      ending = node.end_span
      unless node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
             !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
             node.integer_literal.nil? && ending && children.size >= 2 &&
             case_subject_node?(children.first.kind) &&
             @layout.keyword_matches_at?(node.span.start_byte, "case") &&
             ending.start_byte < ending.end_byte && @layout.keyword_span_matches?(ending, "end") &&
             node.span.start_byte < children.first.span.start_byte &&
             node.span.end_byte == ending.end_byte &&
             @layout.skip_complete_syntax_trivia(node.span.start_byte + 4, children.first.span.start_byte) == children.first.span.start_byte &&
             line_terminator_free?(node.span.start_byte + 4, children.first.span.start_byte)
        raise ArgumentError.new("Case requires a source-owned subject, ordered arms, and exact end token")
      end

      arms = children[1..].select(&.kind.when_arm?)
      optional_else = children.last.kind.else_arm?
      expected_arm_count = children.size - 1 - (optional_else ? 1 : 0)
      unless arms.size == expected_arm_count && expected_arm_count > 0 &&
             (!optional_else || children.last.kind.else_arm?)
        raise ArgumentError.new("Case requires one or more ordered WhenArm children and an optional final ElseArm")
      end

      prior_end = children.first.span.end_byte
      arms.each do |arm|
        unless arm.span.start_byte > prior_end && gap_has_line_break?(prior_end, arm.span.start_byte)
          raise ArgumentError.new("Case subject and arms require source-owned line separators")
        end
        prior_end = arm.span.end_byte
      end
      if optional_else
        else_arm = children.last
        unless else_arm.span.start_byte > prior_end && gap_has_line_break?(prior_end, else_arm.span.start_byte)
          raise ArgumentError.new("Case ElseArm must follow its WhenArm children on a new line")
        end
        prior_end = else_arm.span.end_byte
      end
      unless prior_end < ending.start_byte && gap_has_line_break?(prior_end, ending.start_byte)
        raise ArgumentError.new("Case requires a line separator before its closing end")
      end
    end

    private def validate_when_arm!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      header_end = children[0]?.try(&.span.end_byte)
      body_start = children[1]?.try(&.span.start_byte)
      inline_then = if header_end && body_start
                      inline_then_gap?(header_end, body_start)
                    else
                      false
                    end
      unless plain_wrapper?(node) && children.size == 2 && children[0].kind.when_header? &&
             children[1].kind.when_body? && node.span.start_byte == children[0].span.start_byte &&
             node.span.end_byte == children[1].span.end_byte &&
             (gap_has_line_break?(children[0].span.end_byte, children[1].span.start_byte) ||
             (inline_then && children[1].children.size == 1))
        raise ArgumentError.new("WhenArm requires one source-owned WhenHeader and following WhenBody")
      end
    end

    private def validate_when_header!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless plain_wrapper?(node) && !children.empty? && @layout.keyword_matches_at?(node.span.start_byte, "when") &&
             node.span.end_byte == children.last.span.end_byte &&
             node.span.start_byte + 4 <= children.first.span.start_byte &&
             @layout.skip_complete_syntax_trivia(node.span.start_byte + 4, children.first.span.start_byte) == children.first.span.start_byte &&
             line_terminator_free?(node.span.start_byte + 4, children.first.span.start_byte)
        raise ArgumentError.new("WhenHeader requires one or more source-owned conditions after when")
      end

      children.each_with_index do |condition, index|
        unless when_condition_node?(condition.kind)
          raise ArgumentError.new("WhenHeader children must be condition expressions")
        end
        next if index == children.size - 1

        next_condition = children[index + 1]
        comma = @layout.skip_horizontal_only(condition.span.end_byte, next_condition.span.start_byte)
        unless comma && comma < next_condition.span.start_byte && @revision.byte_at(comma) == ','.ord.to_u8 &&
               @layout.skip_complete_syntax_trivia(comma + 1, next_condition.span.start_byte) == next_condition.span.start_byte
          raise ArgumentError.new("WhenHeader conditions must be separated by source-owned commas")
        end
      end
    end

    private def validate_statement_body!(node : SyntaxNode, children : Array(SyntaxNode), label : String) : Nil
      unless plain_wrapper?(node) && !children.empty? &&
             node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
             children.all? { |child| case_statement_node?(child.kind) }
        raise ArgumentError.new("#{label} requires one or more admitted direct statements")
      end
      validate_statement_gaps!(children, label)
    end

    private def validate_ordered_statement_container!(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      label : String,
    ) : Nil
      unless plain_wrapper?(node) && !children.empty? &&
             node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte
        raise ArgumentError.new("#{label} requires one or more direct statements")
      end

      children.each_with_index do |child, index|
        next if index == children.size - 1

        following = children[index + 1]
        unless child.span.end_byte <= following.span.start_byte &&
               @layout.skip_complete_control_separators(child.span.end_byte, following.span.start_byte) == following.span.start_byte &&
               has_control_separator?(child.span.end_byte, following.span.start_byte)
          raise ArgumentError.new("#{label} statements require source-owned ordered separators")
        end
      end
    end

    private def validate_else_arm!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      keyword = node.name_span
      inline_gap = keyword && !children.empty? &&
                   @layout.skip_horizontal_only(keyword.end_byte, children.first.span.start_byte) ==
                   children.first.span.start_byte
      unless node.name.nil? && node.value.nil? && node.call_form.nil? && !node.path_is_absolute &&
             !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
             node.integer_literal.nil? && keyword && !children.empty? &&
             keyword.start_byte == node.span.start_byte && @layout.keyword_span_matches?(keyword, "else") &&
             node.span.end_byte == children.last.span.end_byte &&
             keyword.end_byte < children.first.span.start_byte &&
             (gap_has_line_break?(keyword.end_byte, children.first.span.start_byte) ||
             (inline_gap && children.size == 1)) &&
             children.all? { |child| case_statement_node?(child.kind) }
        raise ArgumentError.new("ElseArm requires its exact else token and nonempty direct statements")
      end
      validate_statement_gaps!(children, "ElseArm")
    end

    private def inline_then_gap?(start_byte : Int64, finish_byte : Int64) : Bool
      then_start = @layout.skip_horizontal_only(start_byte, finish_byte)
      return false unless then_start && then_start + "then".bytesize <= finish_byte &&
                          @layout.keyword_matches_at?(then_start, "then")
      @layout.skip_horizontal_only(then_start + "then".bytesize, finish_byte) == finish_byte
    end

    private def validate_statement_gaps!(children : Array(SyntaxNode), label : String) : Nil
      children.each_with_index do |child, index|
        next if index == children.size - 1

        following = children[index + 1]
        unless gap_has_line_break?(child.span.end_byte, following.span.start_byte)
          raise ArgumentError.new("#{label} statements require source-owned line separators")
        end
      end
    end

    private def validate_statement_owner!(
      index : Int32,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
      control_ancestor : Bool,
      case_assignment_route : Bool = false,
    ) : Nil
      parent_index_value = parent_index[index]
      unless parent_index_value >= 0
        raise ArgumentError.new("Case control must reach an admitted nominal method or Case-arm statement slot")
      end

      parent = nodes[parent_index_value]
      case parent.kind
      when .assign?
        validate_assignment_case_owner!(parent_index_value, index, nodes)
        validate_statement_owner!(parent_index_value, nodes, parent_index, control_ancestor, true)
      when .method_body?
        validate_nominal_method_body_owner!(parent_index_value, nodes, parent_index, control_ancestor)
      when .when_body?, .else_arm?
        unless parent.children.any? { |child| child == nodes[index].ref }
          raise ArgumentError.new("Case control must occupy a direct Case-arm statement slot")
        end
        validate_case_arm_owner!(parent, nodes, parent_index, control_ancestor, case_assignment_route)
      when .if?, .unless?
        unless source_linked_chain_child?(parent_index_value, index, nodes, parent_index)
          validate_control_then_owner!(parent_index_value, nodes[index].ref, nodes)
        end
        validate_statement_owner!(parent_index_value, nodes, parent_index, true, case_assignment_route)
      when .while?
        unless parent.children.size == 2 && parent.children[1] == nodes[index].ref
          raise ArgumentError.new("Case must occupy child slot 1 of an authenticated While body")
        end
        unless direct_case_or_case_assignment?(index, nodes)
          raise ArgumentError.new("While body must directly own a Case or its local assignment")
        end
        validate_while_body_owner!(parent_index_value, parent.children[1], nodes, parent_index)
      when .expressions?
        container_index = parent_index[parent_index_value]
        unless container_index >= 0
          raise ArgumentError.new("Case Expressions must belong to a direct admitted statement body")
        end

        container = nodes[container_index]
        if container.kind.method_body?
          unless container.children.size == 1 && container.children.first == parent.ref
            raise ArgumentError.new("Case Expressions must be the exact nominal MethodBody")
          end
          validate_nominal_method_body_owner!(container_index, nodes, parent_index, control_ancestor)
        elsif container.kind.when_body? || container.kind.else_arm?
          unless container.children.any? { |child| child == parent.ref }
            raise ArgumentError.new("Case Expressions must be a direct Case-arm statement body")
          end
          validate_case_arm_owner!(container, nodes, parent_index, control_ancestor, case_assignment_route)
        elsif container.kind.if? || container.kind.unless?
          validate_control_then_owner!(container_index, nodes[index].ref, nodes)
          validate_statement_owner!(container_index, nodes, parent_index, true, case_assignment_route)
        elsif container.kind.while?
          unless container.children.size == 2 && container.children[1] == parent.ref &&
                 parent.children.any? { |child| child == nodes[index].ref }
            raise ArgumentError.new("Case Expressions must be the exact While body containing its direct statement")
          end
          unless direct_case_or_case_assignment?(index, nodes)
            raise ArgumentError.new("While Expressions must directly contain a Case or its local assignment")
          end
          validate_ordered_statement_container!(
            parent,
            parent.children.map { |child| nodes[child.index.to_i32] },
            "While body"
          )
          validate_while_body_owner!(container_index, parent.ref, nodes, parent_index)
        else
          raise ArgumentError.new("Case Expressions must be the exact block-control then body")
        end
      when .block?
        unless case_assignment_route && !nodes[index].kind.case?
          raise ArgumentError.new("Case must not bypass its assignment owner in a call-block body")
        end
        validate_call_block_statement_owner!(parent_index_value, index, nodes, parent_index, control_ancestor, case_assignment_route)
      else
        raise ArgumentError.new("Case control must occupy a direct nominal or Case-arm statement slot")
      end
    end

    private def validate_assignment_case_owner!(
      assignment_index : Int32,
      case_index : Int32,
      nodes : Array(SyntaxNode),
    ) : Nil
      assignment = nodes[assignment_index]
      unless assignment.kind.assign? && assignment.children.size == 2 &&
             assignment.children[1] == nodes[case_index].ref && direct_case_or_case_assignment?(assignment_index, nodes)
        raise ArgumentError.new("Case assignment must be an exact local Var = Case source edge")
      end
    end

    private def direct_case_or_case_assignment?(index : Int32, nodes : Array(SyntaxNode)) : Bool
      statement = nodes[index]?
      return false unless statement
      return true if statement.kind.case?
      return false unless statement.kind.assign? && statement.children.size == 2

      target = nodes[statement.children[0].index.to_i32]?
      value = nodes[statement.children[1].index.to_i32]?
      !!(target && value && target.kind.var? && value.kind.case? &&
        @layout.valid_horizontal_assignment_layout?(statement.span, target.span, value.span))
    end

    private def validate_call_block_statement_owner!(
      block_index : Int32,
      statement_index : Int32,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
      control_ancestor : Bool,
      case_assignment_route : Bool,
    ) : Nil
      block = nodes[block_index]
      statement = nodes[statement_index]
      unless block.kind.block? && block.children.includes?(statement.ref) &&
             @named_call_source_index.try(&.do_block_owns_body_span?(block.span, statement.span)) == true
        raise ArgumentError.new("Case assignment must be a direct statement in an authenticated call-block body")
      end

      call_block_index = parent_index[block_index]
      unless call_block_index >= 0
        raise ArgumentError.new("Case assignment call-block must have a source-owned CallWithBlock parent")
      end
      call_block = nodes[call_block_index]
      valid_call_block_owner = false
      if call_block.kind.call_with_block? && call_block.children.size == 2 &&
         call_block.children[1] == block.ref
        if call_ref = call_block.children.first?
          if call = nodes[call_ref.index.to_i32]?
            valid_call_block_owner = call.kind.call? &&
                                     (call.receiver_call_block_owner? ||
                                      (call.call_form == CallForm::Implicit && call.children.empty?))
          end
        end
      end
      unless valid_call_block_owner
        raise ArgumentError.new("Case assignment call-block must belong to an admitted CallWithBlock owner")
      end

      validate_statement_owner!(call_block_index, nodes, parent_index, control_ancestor, case_assignment_route)
    end

    # While is a statement owner only through its exact body edge and only
    # when the loop itself is a direct ordinary receiver-free method-body
    # statement. Generic control/callback nesting never inherits this grant.
    private def validate_while_body_owner!(
      while_index : Int32,
      body_ref : NodeRef,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
    ) : Nil
      while_node = nodes[while_index]
      unless while_node.kind.while? && while_node.children.size == 2 && while_node.children[1] == body_ref &&
             valid_while_case_source_shape?(while_node, nodes)
        raise ArgumentError.new("Case must occupy child slot 1 of an authenticated While body")
      end

      while_parent_index = parent_index[while_index]
      unless while_parent_index >= 0
        raise ArgumentError.new("While-body Case requires a direct ordinary MethodBody owner")
      end

      while_parent = nodes[while_parent_index]
      method_body_index = if while_parent.kind.method_body?
                            unless while_parent.children.size == 1 && while_parent.children.first == while_node.ref
                              raise ArgumentError.new("While must be the exact single statement of its MethodBody")
                            end
                            while_parent_index
                          elsif while_parent.kind.expressions?
                            unless while_parent.children.size >= 2 && while_parent.children.includes?(while_node.ref)
                              raise ArgumentError.new("While must be a direct ordered MethodBody statement")
                            end
                            validate_ordered_statement_container!(
                              while_parent,
                              while_parent.children.map { |child| nodes[child.index.to_i32] },
                              "MethodBody"
                            )
                            method_body_parent = parent_index[while_parent_index]
                            unless method_body_parent >= 0 && nodes[method_body_parent].kind.method_body? &&
                                   nodes[method_body_parent].children.size == 1 &&
                                   nodes[method_body_parent].children.first == while_parent.ref
                              raise ArgumentError.new("While Expressions must be the exact MethodBody")
                            end
                            method_body_parent
                          else
                            raise ArgumentError.new("While-body Case requires a direct ordinary MethodBody owner")
                          end

      method_index = parent_index[method_body_index]
      unless method_index >= 0 && nodes[method_index].kind.method_def? &&
             nodes[method_index].children.size == 2 &&
             nodes[nodes[method_index].children[0].index.to_i32].kind.method_signature? &&
             nodes[method_index].children[1] == nodes[method_body_index].ref
        raise ArgumentError.new("While-body Case requires a receiver-free nominal MethodDef")
      end
      validate_nominal_method_body_owner!(method_body_index, nodes, parent_index, false)
    end

    private def valid_while_case_source_shape?(node : SyntaxNode, nodes : Array(SyntaxNode)) : Bool
      return false unless node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
                          !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
                          node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? &&
                          node.block_parameters.empty? && node.span.end_byte >= node.span.start_byte + 8

      condition = nodes[node.children[0].index.to_i32]?
      body = nodes[node.children[1].index.to_i32]?
      return false unless condition && body && @layout.keyword_matches_at?(node.span.start_byte, "while") &&
                          @layout.keyword_matches_at?(node.span.end_byte - 3, "end") &&
                          @layout.skip_complete_syntax_trivia(node.span.start_byte + 5, condition.span.start_byte) == condition.span.start_byte &&
                          condition.span.end_byte <= body.span.start_byte &&
                          @layout.skip_complete_control_separators(condition.span.end_byte, body.span.start_byte) == body.span.start_byte &&
                          has_control_separator?(condition.span.end_byte, body.span.start_byte) &&
                          body.span.end_byte <= node.span.end_byte - 3 &&
                          @layout.skip_complete_control_separators(body.span.end_byte, node.span.end_byte - 3) == node.span.end_byte - 3 &&
                          has_control_separator?(body.span.end_byte, node.span.end_byte - 3)
      true
    end

    private def validate_control_then_owner!(control_index : Int32, statement_ref : NodeRef, nodes : Array(SyntaxNode)) : Nil
      control = nodes[control_index]
      children = control.children.map { |child| nodes[child.index.to_i32] }
      ending = control.end_span
      source_member = @if_chain_source_index.try(&.member_at(control.span.start_byte))
      chain_boundary = if source_member.try(&.outgoing?)
                         source_member.not_nil!.outgoing_marker_start_byte
                       elsif source_member.try(&.explicit_else?)
                         source_member.not_nil!.final_else_marker_start_byte
                       else
                         nil
                       end
      chain_then_body = !chain_boundary.nil? && control.kind.if?
      valid_implicit_else = children.size == 3 && children[2].kind.nop? && ending &&
                            children[2].span.start_byte == ending.start_byte &&
                            children[2].span.end_byte == ending.start_byte
      valid_chain_else = chain_then_body && children.size == 3 &&
                         (source_member.not_nil!.outgoing? ? children[2].kind.if? : true)
      unless (control.kind.if? || control.kind.unless?) && ending && children.size == 3 &&
             (valid_implicit_else || valid_chain_else) && ending.start_byte < ending.end_byte &&
             control.span.end_byte == ending.end_byte && @layout.keyword_span_matches?(ending, "end")
        raise ArgumentError.new("Case control owner must be a block If/Unless with its implicit Nop else")
      end

      condition = children[0]
      then_body = children[1]
      boundary = chain_boundary || ending.start_byte
      unless condition.span.end_byte < then_body.span.start_byte &&
             gap_has_line_break?(condition.span.end_byte, then_body.span.start_byte) &&
             then_body.span.end_byte < boundary && gap_has_line_break?(then_body.span.end_byte, boundary)
        raise ArgumentError.new("Case control then edges require source-owned line-separated, non-semicolon gaps")
      end

      if then_body.ref == statement_ref
        unless case_statement_node?(then_body.kind)
          raise ArgumentError.new("Case control singleton then body must be an admitted statement")
        end
      elsif then_body.kind.expressions?
        unless then_body.children.any? { |child| child == statement_ref } && !then_body.children.empty?
          raise ArgumentError.new("Case control Expressions must contain its direct then statement")
        end
        validate_statement_body!(then_body, then_body.children.map { |child| nodes[child.index.to_i32] }, "Case control then body")
      else
        raise ArgumentError.new("Case must occupy the singleton or direct Expressions block-control then slot")
      end
    end

    # Case ownership is checked before the final If-chain seal. This provisional
    # exception admits only the source-authenticated child-2 link while ancestry
    # continues toward the already-admitted method or Case-arm statement slot.
    private def source_linked_chain_child?(
      previous_index : Int32,
      current_index : Int32,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
    ) : Bool
      previous = nodes[previous_index]?
      current = nodes[current_index]?
      return false unless previous && current && previous.kind.if? && current.kind.if?
      return false unless parent_index[current_index]? == previous_index && previous.children.size == 3 &&
                          previous.children[2] == current.ref

      previous_member = @if_chain_source_index.try(&.member_at(previous.span.start_byte))
      current_member = @if_chain_source_index.try(&.member_at(current.span.start_byte))
      return false unless previous_member && current_member && previous_member.outgoing? && current_member.incoming?

      marker_start = previous_member.outgoing_marker_start_byte
      return false unless marker_start && marker_start == current.span.start_byte &&
                          current_member.incoming_marker_start_byte == marker_start &&
                          previous_member.control_start_byte == current_member.control_start_byte

      index = @if_chain_source_index
      return false unless index
      control = index.control_for_marker(marker_start)
      return false unless control && control.start_byte == previous_member.control_start_byte &&
                          previous_member.end_start_byte == control.end_start_byte &&
                          previous_member.end_end_byte == control.end_end_byte &&
                          current_member.end_start_byte == control.end_start_byte &&
                          current_member.end_end_byte == control.end_end_byte

      previous_candidates = @if_nodes_by_start[previous_member.start_byte]?
      current_candidates = @if_nodes_by_start[current_member.start_byte]?
      return false unless previous_candidates && previous_candidates.size == 1 && previous_candidates.first.ref == previous.ref
      return false unless current_candidates && current_candidates.size == 1 && current_candidates.first.ref == current.ref

      previous.span.end_byte == control.end_end_byte && exact_chain_end_span?(previous, control.end_start_byte, control.end_end_byte) &&
        current.span.end_byte == control.end_end_byte && exact_chain_end_span?(current, control.end_start_byte, control.end_end_byte)
    end

    private def exact_chain_end_span?(node : SyntaxNode, start_byte : Int64, end_byte : Int64) : Bool
      ending = node.end_span
      return false unless ending

      ending.start_byte == start_byte && ending.end_byte == end_byte
    end

    private def validate_nominal_method_body_owner!(
      method_body_index : Int32,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
      control_ancestor : Bool,
    ) : Nil
      method_index = parent_index[method_body_index]
      unless method_index >= 0
        raise ArgumentError.new("Case MethodBody must belong to a receiver-free nominal MethodDef")
      end
      method = nodes[method_index]
      owner_member_index = method_index
      if method.kind.method_def? && method.children.size == 2 &&
         nodes[method.children.first.index.to_i32].kind.method_signature? &&
         method.children.last == nodes[method_body_index].ref
        method_parent_index = parent_index[method_index]
        visibility_wrapper = method_parent_index >= 0 && nodes[method_parent_index].kind.visibility_modifier?
        unless ReceiverFreeNominalMethodOwnerValidator.new(nodes, @layout).valid_for_case?(
                 method_index, parent_index, visibility_wrapper
               )
          raise ArgumentError.new("Case requires a source-authenticated receiver-free nominal method")
        end
        if visibility_wrapper
          if control_ancestor
            raise ArgumentError.new("visibility-wrapped Case cannot inherit a nested Case grant through If/Unless")
          end
          owner_member_index = method_parent_index
        end
      elsif method.kind.method_def? && method.children.size == 3 &&
            nodes[method.children[0].index.to_i32].kind.method_self_receiver? &&
            nodes[method.children[1].index.to_i32].kind.method_signature? &&
            method.children[2] == nodes[method_body_index].ref
        if control_ancestor
          raise ArgumentError.new("receiver Case arms cannot inherit a nested Case grant through If/Unless")
        end
        method_parent_index = parent_index[method_index]
        if method_parent_index >= 0 && nodes[method_parent_index].kind.visibility_modifier?
          unless VisibilitySelfNominalMethodOwnerValidator.new(nodes, @layout).valid_for_case?(method_index, parent_index)
            raise ArgumentError.new("visibility receiver Case requires its exact source-owned wrapper and nominal method")
          end
          owner_member_index = method_parent_index
        else
          unless DirectSelfNominalMethodOwnerValidator.new(nodes, @layout).valid_for_case?(method_index, parent_index)
            raise ArgumentError.new("receiver Case requires an authenticated typed direct-self nominal method")
          end
        end
      else
        raise ArgumentError.new("Case MethodBody must belong to an admitted nominal MethodDef")
      end
      nominal_body_index = parent_index[owner_member_index]
      unless nominal_body_index >= 0 && nodes[nominal_body_index].kind.nominal_body?
        raise ArgumentError.new("Case MethodDef must be a direct NominalBody member")
      end
      owner_index = parent_index[nominal_body_index]
      body = nodes[nominal_body_index]
      unless owner_index >= 0 && nodes[owner_index].kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
             nodes[owner_index].children.last? == body.ref
        raise ArgumentError.new("Case requires the final NominalBody of a ClassDef/ModuleDef owner")
      end
    end

    private def validate_case_arm_owner!(
      parent : SyntaxNode,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
      control_ancestor : Bool,
      case_assignment_route : Bool,
    ) : Nil
      if parent.kind.when_body?
        arm_index = parent_index[parent.ref.index.to_i32]
        unless arm_index >= 0 && nodes[arm_index].kind.when_arm? && nodes[arm_index].children[1]? == parent.ref
          raise ArgumentError.new("Case WhenBody must occupy child slot 1 of a WhenArm")
        end
        owner_case_index = parent_index[arm_index]
        arm = nodes[arm_index]
        unless owner_case_index >= 0 && nodes[owner_case_index].kind.case? &&
               nodes[owner_case_index].children[1..].any? { |child| child == arm.ref }
          raise ArgumentError.new("Case WhenArm must belong to an ordered Case arm slot")
        end
      else
        owner_case_index = parent_index[parent.ref.index.to_i32]
        unless owner_case_index >= 0 && nodes[owner_case_index].kind.case? &&
               nodes[owner_case_index].children.last? == parent.ref
          raise ArgumentError.new("Case ElseArm must be the optional final child of its Case")
        end
      end

      validate_statement_owner!(owner_case_index, nodes, parent_index, control_ancestor, case_assignment_route)
    end

    private def parent_node(index : Int32, nodes : Array(SyntaxNode), parent_index : Array(Int32)) : SyntaxNode?
      parent = parent_index[index]
      parent >= 0 ? nodes[parent] : nil
    end

    private def plain_wrapper?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil?
    end

    private def expression_node?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::NumberLiteral, SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral,
        SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral, SyntaxNodeKind::SymbolLiteral, SyntaxNodeKind::NilPredicate,
        SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast, SyntaxNodeKind::Var, SyntaxNodeKind::Call, SyntaxNodeKind::ClassVariable,
        SyntaxNodeKind::ReadInstanceVar, SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::Path,
        SyntaxNodeKind::And, SyntaxNodeKind::Or, SyntaxNodeKind::Not)
    end

    private def when_condition_node?(kind : SyntaxNodeKind) : Bool
      expression_node?(kind) || kind.hash_literal?
    end

    private def case_subject_node?(kind : SyntaxNodeKind) : Bool
      expression_node?(kind) || kind.in?(SyntaxNodeKind::Assign, SyntaxNodeKind::If, SyntaxNodeKind::Unless)
    end

    private def case_statement_node?(kind : SyntaxNodeKind) : Bool
      expression_node?(kind) || kind.in?(SyntaxNodeKind::Assign, SyntaxNodeKind::CallWithBlock,
        SyntaxNodeKind::If, SyntaxNodeKind::Unless, SyntaxNodeKind::Return, SyntaxNodeKind::Break,
        SyntaxNodeKind::Next, SyntaxNodeKind::Case)
    end

    private def validate_case_subject_call_blocks!(node : SyntaxNode, nodes : Array(SyntaxNode)) : Nil
      subject = node.children.first?
      raise ArgumentError.new("Case requires a subject") unless subject

      pending = [subject]
      while ref = pending.pop?
        child = nodes[ref.index.to_i32]
        raise ArgumentError.new("Case subject cannot contain a CallWithBlock") if child.kind.call_with_block?
        child.children.each { |nested| pending << nested }
      end
    end

    private def gap_has_line_break?(start : Int64, finish : Int64) : Bool
      return false if start >= finish || @layout.skip_complete_syntax_trivia(start, finish) != finish
      cursor = start
      while cursor < finish
        byte = @revision.byte_at(cursor)
        return true if byte == 0x0a_u8
        if byte == 0x0d_u8 && cursor + 1 < finish && @revision.byte_at(cursor + 1) == 0x0a_u8
          return true
        end
        cursor += 1
      end
      false
    end

    private def has_control_separator?(start_byte : Int64, end_byte : Int64) : Bool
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

    private def line_terminator_free?(start : Int64, finish : Int64) : Bool
      return false if start > finish
      cursor = start
      while cursor < finish
        return false if @revision.byte_at(cursor).in?(0x0a_u8, 0x0d_u8)
        cursor += 1
      end
      true
    end
  end
end
