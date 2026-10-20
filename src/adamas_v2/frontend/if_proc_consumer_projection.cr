require "set"

module AdamasV2
  # Projects the historical ProcLiteral consumer membership after ordinary
  # assignment and If shape/source validation. This compatibility projection
  # never decides whether common If/Unless syntax is admitted.
  private class IfProcConsumerProjection
    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @if_chain_index : IfChainSourceIndex
    @layout : SyntaxSourceLayout
    @proc_if_consumer_members : Set(NodeRef)

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @if_chain_index : IfChainSourceIndex,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @proc_if_consumer_members = Set(NodeRef).new
    end

    # ParseSession uses this only as an untrusted ProcLiteral preflight. The
    # immutable SyntaxTree path rebuilds and validates the parent map separately.
    def preflight_members : Set(NodeRef)
      parents = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent_index|
        node.children.each do |child|
          child_index = child.index.to_i32
          unless child.owner == @root.owner && child_index >= 0 && child_index < @nodes.size
            raise ArgumentError.new("If consumer preflight child ref is outside the syntax arena")
          end
          unless parents[child_index] == -1
            raise ArgumentError.new("If consumer preflight child has multiple parents")
          end
          parents[child_index] = parent_index.to_i32
        end
      end
      validate_ownership!(parents)
    end

    def validate_ownership!(parents : Array(Int32)) : Set(NodeRef)
      raise ArgumentError.new("If consumer parent map must match the syntax arena") unless parents.size == @nodes.size
      members = Set(NodeRef).new
      @nodes.each do |assignment|
        next unless assignment.kind.assign? && assignment.children.size == 2
        next if assignment.ref == @root

        target = resolve(assignment.children[0])
        next unless target.kind.var?

        value = resolve(assignment.children[1])
        next unless valid_proc_consumer_if?(value)
        next unless valid_proc_consumer_route?(assignment.ref.index.to_i32, parents)

        collect_validated_if_arm_members(value.ref, members)
      end
      @proc_if_consumer_members = members
      members
    end

    def proc_if_consumer_member?(ref : NodeRef) : Bool
      @proc_if_consumer_members.includes?(ref)
    end

    # The seed's full nested If tree has already passed valid_proc_consumer_if?.
    # Collection only projects those validated direct arm links; it does not
    # repeat recursive eligibility checks at every nested node.
    private def collect_validated_if_arm_members(root : NodeRef, members : Set(NodeRef)) : Nil
      node = resolve(root)
      members << node.ref
      {1, 2}.each do |slot|
        child = resolve(node.children[slot])
        next unless child.kind.if?
        next if slot == 2 && source_linked_elsif_child?(node, child)

        collect_validated_if_arm_members(child.ref, members)
      end
    end

    # ProcLiteral historically consumes only block-prefix Ifs with ordinary
    # expression conditions/arms. A nested If participates only when it is the
    # complete then/else child; source-linked elsif members remain owned by the
    # separate chain view.
    private def valid_proc_consumer_if?(node : SyntaxNode) : Bool
      return false unless block_prefix_if?(node) && node.children.size == 3

      condition = resolve(node.children[0])
      return false unless ordinary_proc_expression?(condition)

      {1, 2}.all? do |slot|
        branch = resolve(node.children[slot])
        if branch.kind.if?
          if slot == 2 && source_linked_elsif_child?(node, branch)
            false
          else
            valid_proc_consumer_if?(branch)
          end
        else
          ordinary_proc_expression?(branch)
        end
      end
    end

    private def block_prefix_if?(node : SyntaxNode) : Bool
      ending = node.end_span
      return false unless node.kind.if? && ending
      return false unless node.span.start_byte < ending.start_byte && ending.end_byte == node.span.end_byte
      return false unless @layout.span_matches_at?(node.span.start_byte, "if") && @layout.span_matches?(ending, "end")

      member = @if_chain_index.member_at(node.span.start_byte)
      !member || member.root?
    end

    private def ordinary_proc_expression?(node : SyntaxNode) : Bool
      return false unless SyntaxNodeExpressionValidator.ordinary_expression_kind?(node.kind)
      return false if forbidden_proc_consumer_node?(node)

      node.children.all? do |child_ref|
        !contains_forbidden_proc_consumer_node?(resolve(child_ref))
      end
    end

    private def contains_forbidden_proc_consumer_node?(node : SyntaxNode) : Bool
      return true if forbidden_proc_consumer_node?(node)
      node.children.any? { |child_ref| contains_forbidden_proc_consumer_node?(resolve(child_ref)) }
    end

    private def forbidden_proc_consumer_node?(node : SyntaxNode) : Bool
      forbidden_proc_consumer_kind?(node.kind) ||
        (node.kind.call? && node.call_form.try(&.index_write?) == true)
    end

    private def forbidden_proc_consumer_kind?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::Assign, SyntaxNodeKind::OpAssign, SyntaxNodeKind::If,
        SyntaxNodeKind::Unless, SyntaxNodeKind::While, SyntaxNodeKind::Case,
        SyntaxNodeKind::Return, SyntaxNodeKind::Break, SyntaxNodeKind::Next)
    end

    private def source_linked_elsif_child?(previous : SyntaxNode, current : SyntaxNode) : Bool
      return false unless previous.kind.if? && current.kind.if?
      previous_member = @if_chain_index.member_at(previous.span.start_byte)
      current_member = @if_chain_index.member_at(current.span.start_byte)
      !!(previous_member && current_member && previous_member.outgoing? &&
        previous_member.outgoing_marker_start_byte == current.span.start_byte &&
        current_member.incoming_marker_start_byte == current.span.start_byte &&
        previous_member.control_start_byte == current_member.control_start_byte)
    end

    # This is a compatibility projection for the ProcLiteral consumer only.
    # It deliberately preserves the old receiver-free/self MethodBody and
    # constrained CallWithBlock/ProcLiteralBody corridors; it never gates the
    # common If/Unless grammar or admits root/FunctionDef roots.
    private def valid_proc_consumer_route?(assignment_index : Int32, parents : Array(Int32)) : Bool
      current_index = assignment_index
      remaining = @nodes.size
      while remaining > 0
        remaining -= 1
        parent_index = parents[current_index]?
        return false unless parent_index && parent_index >= 0
        parent = @nodes[parent_index]?
        current = @nodes[current_index]?
        return false unless parent && current
        slot = parent.children.index(current.ref)
        return false unless slot

        if parent.kind.expressions?
          return false if parent.children.size < 2
          current_index = parent_index
        elsif parent.kind.if? || parent.kind.unless?
          return false unless slot.in?(1, 2)
          current_index = parent_index
        elsif parent.kind.while?
          return false unless parent.children.size == 2 && slot == 1
          current_index = parent_index
        elsif parent.kind.when_body? || parent.kind.else_arm?
          current_index = parent_index
        elsif parent.kind.when_arm?
          return false unless slot == 1 && current.kind.when_body?
          current_index = parent_index
        elsif parent.kind.case?
          return false unless slot > 0 && (current.kind.when_arm? || current.kind.else_arm?)
          current_index = parent_index
        elsif parent.kind.block?
          return false unless valid_call_with_block_owner?(parent_index, parents)
          call_block_index = parents[parent_index]?
          return false unless call_block_index && call_block_index >= 0
          current_index = call_block_index
        elsif parent.kind.method_body?
          return parent.children.size == 1 && slot == 0 && valid_method_body_owner?(parent_index, parents)
        elsif parent.kind.proc_literal_body?
          return parent.children.includes?(current.ref) && valid_proc_literal_body_owner?(parent_index, parents)
        else
          return false
        end
      end
      false
    end

    private def valid_call_with_block_owner?(block_index : Int32, parents : Array(Int32)) : Bool
      call_block_index = parents[block_index]?
      return false unless call_block_index && call_block_index >= 0
      call_block = @nodes[call_block_index]?
      return false unless call_block && call_block.kind.call_with_block? && call_block.children.size == 2 &&
                          call_block.children.last? == @nodes[block_index].ref
      call = @nodes[call_block.children.first.index.to_i32]?
      return false unless call && call.kind.call?
      call.receiver_call_block_owner? || (call.call_form == CallForm::Implicit && call.children.empty?)
    end

    private def valid_method_body_owner?(body_index : Int32, parents : Array(Int32)) : Bool
      body = @nodes[body_index]?
      return false unless body && body.kind.method_body? && body.children.size == 1
      method_index = parents[body_index]?
      return false unless method_index && method_index >= 0
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def? && method.children.last? == body.ref

      if method.children.size == 2
        return ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
          .valid?(method_index, parents, allow_visibility_wrapper: true)
      end
      return false unless method.children.size == 3
      receiver = @nodes[method.children[0].index.to_i32]?
      signature = @nodes[method.children[1].index.to_i32]?
      !!(receiver && receiver.kind.method_self_receiver? && signature && signature.kind.method_signature?)
    end

    private def valid_proc_literal_body_owner?(body_index : Int32, parents : Array(Int32)) : Bool
      body = @nodes[body_index]?
      return false unless body && body.kind.proc_literal_body?
      proc_index = parents[body_index]?
      return false unless proc_index && proc_index >= 0
      proc_literal = @nodes[proc_index]?
      !!(proc_literal && proc_literal.kind.proc_literal? && proc_literal.children.last? == body.ref)
    end

    private def resolve(ref : NodeRef) : SyntaxNode
      ref.validate_for!(@root.owner, @nodes.size.to_i64)
      @nodes[ref.index.to_i32]
    end
  end
end
