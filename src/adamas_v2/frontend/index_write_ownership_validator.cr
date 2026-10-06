module AdamasV2
  # Independently proves that every IndexWrite occupies one of the two
  # deliberately narrow receiver-free method-body corridors.
  private class IndexWriteOwnershipValidator
    FAILURE_MESSAGE = "IndexWrite must be a direct statement of a receiver-free nominal method or its direct receiver CallWithBlock"

    def initialize(
      @nodes : Array(SyntaxNode),
      @parent_index : Array(Int32),
    )
    end

    def validate_ownership! : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.call? && node.call_form.try(&.index_write?) == true

        method_body_index = admitted_method_body(index)
        reject_owner! unless method_body_index
        validate_method_owner!(method_body_index.not_nil!)
      end
    end

    private def admitted_method_body(write_index : Int32) : Int32?
      statement_parent = @parent_index[write_index]
      if method_body = method_body_for_statement_parent(statement_parent, @nodes[write_index].ref)
        return method_body
      end

      # A single Block is admitted only as child 1 of one receiver-form
      # CallWithBlock whose wrapper is itself a direct MethodBody statement.
      return nil unless statement_parent >= 0 && @nodes[statement_parent].kind.block?

      block = @nodes[statement_parent]
      call_block_index = @parent_index[statement_parent]
      return nil unless call_block_index >= 0 && valid_receiver_call_block?(call_block_index, block.ref)

      call_block_parent = @parent_index[call_block_index]
      method_body_for_statement_parent(call_block_parent, @nodes[call_block_index].ref)
    end

    private def method_body_for_statement_parent(parent_index : Int32, statement_ref : NodeRef) : Int32?
      return nil if parent_index < 0

      parent = @nodes[parent_index]
      return parent_index if parent.kind.method_body? && parent.children.includes?(statement_ref)
      return nil unless parent.kind.expressions? && parent.children.includes?(statement_ref)

      method_body_index = @parent_index[parent_index]
      return nil unless method_body_index >= 0 && @nodes[method_body_index].kind.method_body?
      return nil unless @nodes[method_body_index].children.includes?(parent.ref)

      method_body_index
    end

    private def valid_receiver_call_block?(call_block_index : Int32, block_ref : NodeRef) : Bool
      wrapper = @nodes[call_block_index]
      children = wrapper.children
      return false unless wrapper.kind.call_with_block? && children.size == 2 && children[1] == block_ref

      receiver = node_for_ref(children[0])
      receiver.kind.call? && receiver.call_form.try(&.receiver?) == true
    end

    private def validate_method_owner!(method_body_index : Int32) : Nil
      method_body = @nodes[method_body_index]
      method_index = @parent_index[method_body_index]
      reject_owner! unless method_index >= 0 && @nodes[method_index].kind.method_def?

      method = @nodes[method_index]
      method_children = method.children
      unless method_children.size == 2 && node_for_ref(method_children[0]).kind.method_signature? &&
             method_children[1] == method_body.ref
        reject_owner!
      end

      # Receiver-bearing and visibility-wrapped definitions have separate
      # disabled statement routes. Only a direct receiver-free MethodDef in
      # the final nominal-body slot can own an IndexWrite.
      nominal_body_index = @parent_index[method_index]
      reject_owner! unless nominal_body_index >= 0 && @nodes[nominal_body_index].kind.nominal_body?

      nominal_body = @nodes[nominal_body_index]
      owner_index = @parent_index[nominal_body_index]
      unless owner_index >= 0 &&
             @nodes[owner_index].kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
             @nodes[owner_index].children.last? == nominal_body.ref
        reject_owner!
      end
    end

    private def node_for_ref(ref : NodeRef) : SyntaxNode
      index = ref.index
      unless index >= 0 && index < @nodes.size && @nodes[index.to_i32].ref == ref
        reject_owner!
      end
      @nodes[index.to_i32]
    end

    private def reject_owner! : NoReturn
      raise ArgumentError.new(FAILURE_MESSAGE)
    end
  end
end
