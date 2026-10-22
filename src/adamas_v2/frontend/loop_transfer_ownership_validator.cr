module AdamasV2
  # Authenticates the narrow statement and callback ancestry that may own a
  # Break/Next node. SyntaxNodeKind alone does not carry an admission grant.
  private class LoopTransferOwnershipValidator
    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @layout : SyntaxSourceLayout
    @prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator? = nil,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @prefix_loop_source_shape_validator = prefix_loop_source_shape_validator ||
                                            PrefixLoopSourceShapeValidator.new(@revision, @layout, @nodes, IfChainSourceIndex.new(@revision))
    end

    def first_unadmitted : SyntaxNode?
      parents = parent_index
      @nodes.each_with_index do |node, index|
        next unless node.kind.in?(SyntaxNodeKind::Break, SyntaxNodeKind::Next)
        return node unless admitted_transfer?(index.to_i32, parents)
      end
      nil
    end

    def validate_ownership!(parents : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.in?(SyntaxNodeKind::Break, SyntaxNodeKind::Next)
        unless admitted_transfer?(index.to_i32, parents)
          raise ArgumentError.new("Break/Next requires an authenticated method statement, loop body, or callback body owner")
        end
      end
    end

    private def admitted_transfer?(index : Int32, parents : Array(Int32)) : Bool
      return false unless parents.size == @nodes.size && index >= 0 && index < @nodes.size
      valid_statement_location?(index, parents, false, false, 0) ||
        DirectSelfWhileTransferOwnerFact.valid?(
          @revision,
          @nodes,
          index,
          parents,
          @prefix_loop_source_shape_validator,
        )
    end

    # Walk only statement-body child edges. `in_while_body` is the sole
    # authority for the typed owner-static route; `in_case_arm` permits the
    # existing authenticated direct-self Case route.
    private def valid_statement_location?(
      index : Int32,
      parents : Array(Int32),
      in_while_body : Bool,
      in_case_arm : Bool,
      remaining : Int32,
    ) : Bool
      return false if remaining > @nodes.size
      parent_index = parents[index]?
      return false unless parent_index && parent_index >= 0
      parent = @nodes[parent_index]?
      return false unless parent
      child_index = child_position(parent, @nodes[index].ref)
      return false unless child_index >= 0

      if parent.kind.expressions?
        return false if parent.children.size < 2
        return valid_statement_location?(parent_index, parents, in_while_body, in_case_arm, remaining + 1)
      end

      if parent.kind.in?(SyntaxNodeKind::If, SyntaxNodeKind::Unless)
        allowed_body = if parent.end_span
                         child_index.in?(1, 2)
                       else
                         child_index == 1 && SyntaxNodeExpressionValidator.postfix_control_node?(parent, resolved_children(parent))
                       end
        return false unless allowed_body
        return valid_statement_location?(parent_index, parents, in_while_body, in_case_arm, remaining + 1)
      end

      if parent.kind.while? || parent.kind.until?
        return false unless child_index == 1 && @prefix_loop_source_shape_validator.valid_loop?(parent)
        return valid_statement_location?(parent_index, parents, true, in_case_arm, remaining + 1)
      end

      if parent.kind.when_body? || parent.kind.else_arm?
        return false unless parent.children.includes?(@nodes[index].ref)
        return valid_statement_location?(parent_index, parents, in_while_body, true, remaining + 1)
      end

      if parent.kind.when_arm?
        return false unless child_index == 1
        return valid_statement_location?(parent_index, parents, in_while_body, true, remaining + 1)
      end

      if parent.kind.case?
        return false unless child_index > 0
        return valid_statement_location?(parent_index, parents, in_while_body, true, remaining + 1)
      end

      if parent.kind.block?
        owner_index = parents[parent_index]?
        return false unless owner_index && owner_index >= 0
        owner = @nodes[owner_index]?
        return false unless owner && owner.kind.call_with_block? && owner.children.size == 2 && owner.children.last? == parent.ref
        return valid_call_block_host?(owner_index, parents, remaining + 1)
      end

      if parent.kind.method_body?
        return false unless parent.children.size == 1 && parent.children.first == @nodes[index].ref
        method_index = parents[parent_index]?
        return false unless method_index && method_index >= 0
        return valid_method_body_host?(method_index, parents, in_while_body, in_case_arm)
      end

      false
    end

    # Callback bodies have a separate authority from bare statement roots.
    # The Block must be CallWithBlock child 1, and its call must occupy one of
    # the expression placements observed in this parser slice.
    private def valid_call_block_host?(index : Int32, parents : Array(Int32), remaining : Int32) : Bool
      return false if remaining > @nodes.size
      call_with_block = @nodes[index]?
      return false unless call_with_block && call_with_block.kind.call_with_block? && call_with_block.children.size == 2
      call = @nodes[call_with_block.children.first.index.to_i32]?
      block = @nodes[call_with_block.children.last.index.to_i32]?
      return false unless call && call.kind.call? && block && block.kind.block? && parents[block.ref.index.to_i32]? == index
      valid_callback_expression_host?(index, parents, remaining + 1)
    end

    private def valid_callback_expression_host?(index : Int32, parents : Array(Int32), remaining : Int32) : Bool
      return false if remaining > @nodes.size
      parent_index = parents[index]?
      return false unless parent_index && parent_index >= 0
      parent = @nodes[parent_index]?
      return false unless parent
      child_index = child_position(parent, @nodes[index].ref)

      if parent.kind.not?
        return false unless child_index == 0 && parent.children.size == 1
        return valid_not_callback_host?(parent_index, parents, remaining + 1)
      end

      if parent.kind.in?(SyntaxNodeKind::If, SyntaxNodeKind::Unless) && parent.end_span.nil?
        return false unless child_index == 0 && SyntaxNodeExpressionValidator.postfix_control_node?(parent, resolved_children(parent))
        return valid_callback_statement_location?(parent_index, parents, remaining + 1)
      end

      if parent.kind.assign?
        return false unless child_index == 1 && parent.children.size == 2
        return valid_callback_statement_location?(parent_index, parents, remaining + 1)
      end

      # A bare CallWithBlock can be a direct statement. Other wrappers are
      # accepted only through the exact Not path below.
      valid_callback_statement_location?(index, parents, remaining + 1)
    end

    private def valid_not_callback_host?(index : Int32, parents : Array(Int32), remaining : Int32) : Bool
      return false if remaining > @nodes.size
      parent_index = parents[index]?
      return false unless parent_index && parent_index >= 0
      parent = @nodes[parent_index]?
      return false unless parent
      child_index = child_position(parent, @nodes[index].ref)

      if parent.kind.not?
        return false unless child_index == 0 && parent.children.size == 1
        return valid_not_callback_host?(parent_index, parents, remaining + 1)
      end

      if parent.kind.call? && parent.call_form.try(&.operator?) == true && parent.name.try(&.in?("+", "-", "*")) == true
        return false unless parent.children.size == 2 && child_index == 0
        return valid_callback_expression_placement?(parent_index, parents, remaining + 1)
      end

      if parent.kind.assign?
        return false unless parent.children.size == 2 && child_index == 1
        return valid_callback_statement_location?(parent_index, parents, remaining + 1)
      end

      if parent.kind.in?(SyntaxNodeKind::If, SyntaxNodeKind::Unless) && parent.end_span.nil?
        return false unless child_index == 0 && SyntaxNodeExpressionValidator.postfix_control_node?(parent, resolved_children(parent))
        return valid_callback_statement_location?(parent_index, parents, remaining + 1)
      end

      valid_callback_statement_location?(index, parents, remaining + 1)
    end

    private def valid_callback_expression_placement?(index : Int32, parents : Array(Int32), remaining : Int32) : Bool
      return false if remaining > @nodes.size
      parent_index = parents[index]?
      return false unless parent_index && parent_index >= 0
      parent = @nodes[parent_index]?
      return false unless parent
      child_index = child_position(parent, @nodes[index].ref)

      if parent.kind.assign?
        return false unless parent.children.size == 2 && child_index == 1
        return valid_callback_statement_location?(parent_index, parents, remaining + 1)
      end

      if parent.kind.in?(SyntaxNodeKind::If, SyntaxNodeKind::Unless) && parent.end_span.nil?
        return false unless child_index == 0 && SyntaxNodeExpressionValidator.postfix_control_node?(parent, resolved_children(parent))
        return valid_callback_statement_location?(parent_index, parents, remaining + 1)
      end

      valid_callback_statement_location?(index, parents, remaining + 1)
    end

    # Callback placement is rooted in an admitted method, but that authority
    # is deliberately independent of the bare-transfer method-body grant.
    # This admits receiver/self callbacks while keeping a bare transfer at the
    # same method's root unsupported.
    private def valid_callback_statement_location?(
      index : Int32,
      parents : Array(Int32),
      remaining : Int32,
    ) : Bool
      return false if remaining > @nodes.size
      parent_index = parents[index]?
      return false unless parent_index && parent_index >= 0
      parent = @nodes[parent_index]?
      return false unless parent
      child_index = child_position(parent, @nodes[index].ref)

      if parent.kind.expressions?
        return false if parent.children.size < 2
        return valid_callback_statement_location?(parent_index, parents, remaining + 1)
      end

      if parent.kind.in?(SyntaxNodeKind::If, SyntaxNodeKind::Unless)
        allowed_body = if parent.end_span
                         child_index.in?(1, 2)
                       else
                         child_index == 1 && SyntaxNodeExpressionValidator.postfix_control_node?(parent, resolved_children(parent))
                       end
        return false unless allowed_body
        return valid_callback_statement_location?(parent_index, parents, remaining + 1)
      end

      if parent.kind.while? || parent.kind.until?
        return false unless child_index == 1 && @prefix_loop_source_shape_validator.valid_loop?(parent)
        return valid_callback_statement_location?(parent_index, parents, remaining + 1)
      end

      if parent.kind.when_body? || parent.kind.else_arm?
        return valid_callback_statement_location?(parent_index, parents, remaining + 1)
      end

      if parent.kind.when_arm?
        return false unless child_index == 1
        return valid_callback_statement_location?(parent_index, parents, remaining + 1)
      end

      if parent.kind.case?
        return false unless child_index > 0
        return valid_callback_statement_location?(parent_index, parents, remaining + 1)
      end

      if parent.kind.block?
        owner_index = parents[parent_index]?
        return false unless owner_index && owner_index >= 0
        owner = @nodes[owner_index]?
        return false unless owner && owner.kind.call_with_block? && owner.children.size == 2 && owner.children.last? == parent.ref
        return valid_call_block_host?(owner_index, parents, remaining + 1)
      end

      if parent.kind.method_body?
        return false unless parent.children.size == 1 && parent.children.first == @nodes[index].ref
        method_index = parents[parent_index]?
        return false unless method_index && method_index >= 0
        return valid_callback_method_host?(method_index, parents)
      end

      false
    end

    private def valid_method_body_host?(
      method_index : Int32,
      parents : Array(Int32),
      in_while_body : Bool,
      in_case_arm : Bool,
    ) : Bool
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def?

      receiver_free = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout).valid?(method_index, parents, true)
      return true if receiver_free

      direct_self = DirectSelfNominalMethodOwnerValidator.new(@nodes, @layout).valid?(method_index, parents)
      return false unless direct_self

      return true if in_case_arm && DirectSelfNominalMethodOwnerValidator.new(@nodes, @layout).valid_for_case?(method_index, parents)
      in_while_body && exact_public_int32_owner_static?(method_index, parents)
    end

    private def valid_callback_method_host?(method_index : Int32, parents : Array(Int32)) : Bool
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def?
      return true if ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout).valid?(method_index, parents, true)
      DirectSelfNominalMethodOwnerValidator.new(@nodes, @layout).valid?(method_index, parents)
    end

    private def exact_public_int32_owner_static?(method_index : Int32, parents : Array(Int32)) : Bool
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def? && method.visibility.nil? && method.name != "new" && method.children.size == 3
      receiver = @nodes[method.children[0].index.to_i32]?
      signature = @nodes[method.children[1].index.to_i32]?
      body = @nodes[method.children[2].index.to_i32]?
      return false unless receiver && receiver.kind.method_self_receiver? && receiver.value == "self" &&
                          signature && signature.kind.method_signature? && signature.children.size == 1 &&
                          body && body.kind.method_body? && body.children.size == 1
      result = @nodes[signature.children.first.index.to_i32]?
      return false unless result && result.kind.path? && result.children.size == 1
      segment = @nodes[result.children.first.index.to_i32]?
      return false unless segment && segment.kind.path_segment? && segment.name == "Int32" && !result.path_is_absolute

      body_index = parents[method_index]?
      return false unless body_index && body_index >= 0 && @nodes[body_index].kind.nominal_body?
      owner_index = parents[body_index]?
      return false unless owner_index && owner_index >= 0
      owner = @nodes[owner_index]
      owner.kind.class_def? && owner.children.last? == @nodes[body_index].ref
    end

    private def child_position(parent : SyntaxNode, child : NodeRef) : Int32
      parent.children.index(child) || -1
    end

    private def resolved_children(node : SyntaxNode) : Array(SyntaxNode)
      node.children.compact_map { |ref| @nodes[ref.index.to_i32]? }
    end

    private def parent_index : Array(Int32)
      parents = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each do |child|
          child_index = child.index.to_i32
          return [] of Int32 if child_index < 0 || child_index >= @nodes.size || parents[child_index] != -1
          parents[child_index] = parent.to_i32
        end
      end
      return [] of Int32 unless @root.index >= 0 && @root.index < @nodes.size && parents[@root.index.to_i32] == -1
      parents
    end
  end
end
