module AdamasV2
  # Proves that a RangeLiteral is the index child of an ordinary Var-receiver
  # IndexRead, carried only through ordinary Call argument slots to a
  # receiver-bearing nominal method body.
  private class ExclusiveIndexRangeOwnershipValidator
    FAILURE_MESSAGE = "RangeLiteral must be an exclusive Var...Var index of an ordinary IndexRead in a receiver-method statement corridor"

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?),
    )
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, range_index|
        next unless node.kind.range_literal?

        lower, upper = range_endpoints!(node)
        unless @layout.valid_exclusive_index_range_layout?(node, lower, upper)
          reject_owner!
        end

        index_read_index = parent_index[range_index]
        reject_owner! unless index_read_index >= 0 && @nodes[index_read_index].kind.call?
        index_read = @nodes[index_read_index]
        read_children = index_read.children
        receiver = read_children.size == 2 ? node_for_ref(read_children[0]) : nil
        receiver_name = receiver.try(&.name)
        unless index_read.call_form == CallForm::IndexRead && read_children.size == 2 &&
               read_children[1] == node.ref && receiver && receiver.not_nil!.kind.var? &&
               receiver_name && @layout.valid_identifier_spelling?(receiver_name.not_nil!) &&
               @layout.span_matches?(receiver.not_nil!.span, receiver_name.not_nil!)
          reject_owner!
        end

        method_body_index = admitted_method_body(index_read_index, parent_index)
        reject_owner! unless method_body_index
        validate_endpoint_bindings!(
          lower,
          upper,
          index_read_index,
          method_body_index.not_nil!,
          parent_index
        )
        validate_receiver_method_owner!(method_body_index.not_nil!, parent_index)
      end
    end

    private def validate_endpoint_bindings!(
      lower : SyntaxNode,
      upper : SyntaxNode,
      index_read_index : Int32,
      method_body_index : Int32,
      parent_index : Array(Int32),
    ) : Nil
      names = Set(String).new
      method_index = parent_index[method_body_index]
      reject_owner! unless method_index >= 0
      method = @nodes[method_index]
      method_children = method.children
      reject_owner! unless method.kind.method_def? && method_children.size == 3 &&
                           method_children[2] == @nodes[method_body_index].ref
      signature = node_for_ref(method_children[1])
      reject_owner! unless signature.kind.method_signature?
      signature.children.each do |parameter_ref|
        parameter = node_for_ref(parameter_ref)
        if parameter.kind.method_parameter?
          name = parameter.name
          reject_owner! unless name
          names << name.not_nil!
        end
      end

      statements = direct_method_statements!(method_body_index)
      range_statement_index = direct_statement_root_index!(index_read_index, method_body_index, parent_index)
      position = statements.index(@nodes[range_statement_index].ref)
      reject_owner! unless position
      validate_preceding_statement_separators!(statements, position.not_nil!, signature.span.end_byte)
      statements.first(position.not_nil!).each do |statement_ref|
        statement = node_for_ref(statement_ref)
        next unless statement.kind.assign? && statement.children.size == 2

        target = node_for_ref(statement.children[0])
        if target.kind.var?
          name = target.name
          reject_owner! unless name && @layout.valid_identifier_spelling?(name) &&
                               @layout.span_matches?(target.span, name)
          names << name.not_nil!
        end
      end

      reject_owner! unless names.includes?(lower.name || "") && names.includes?(upper.name || "")
    end

    private def validate_preceding_statement_separators!(
      statements : Array(NodeRef),
      range_position : Int32,
      signature_end : Int64,
    ) : Nil
      first = node_for_ref(statements.first)
      unless signature_end < first.span.start_byte &&
             @layout.skip_complete_control_separators(signature_end, first.span.start_byte) == first.span.start_byte
        reject_owner!
      end

      previous_position = 0
      while previous_position < range_position
        previous = node_for_ref(statements[previous_position])
        current = node_for_ref(statements[previous_position + 1])
        unless previous.span.end_byte < current.span.start_byte &&
               @layout.skip_complete_control_separators(previous.span.end_byte, current.span.start_byte) == current.span.start_byte
          reject_owner!
        end
        previous_position += 1
      end
    end

    private def direct_method_statements!(method_body_index : Int32) : Array(NodeRef)
      method_body = @nodes[method_body_index]
      reject_owner! unless method_body.kind.method_body? && method_body.children.size == 1
      only_child = node_for_ref(method_body.children.first)
      if only_child.kind.expressions?
        only_child.children
      else
        [only_child.ref]
      end
    end

    private def direct_statement_root_index!(
      index_read_index : Int32,
      method_body_index : Int32,
      parent_index : Array(Int32),
    ) : Int32
      current = index_read_index
      loop do
        parent = parent_index[current]
        reject_owner! if parent < 0
        return current if parent == method_body_index

        owner = @nodes[parent]
        if owner.kind.expressions? && parent_index[parent] == method_body_index
          return current
        end

        slot = child_slot!(owner, @nodes[current].ref)
        reject_owner! unless ordinary_call_argument_slot?(owner, slot)
        current = parent
      end
    end

    private def range_endpoints!(node : SyntaxNode) : Tuple(SyntaxNode, SyntaxNode)
      children = node.children
      reject_owner! unless children.size == 2
      lower = node_for_ref(children[0])
      upper = node_for_ref(children[1])
      reject_owner! unless lower.kind.var? && upper.kind.var?
      {lower, upper}
    end

    private def admitted_method_body(index_read_index : Int32, parent_index : Array(Int32)) : Int32?
      current = index_read_index
      loop do
        parent = parent_index[current]
        return nil if parent < 0

        if body = method_body_for_statement_parent(current, parent, parent_index)
          return body
        end

        owner = @nodes[parent]
        child_slot = child_slot!(owner, @nodes[current].ref)
        return nil unless ordinary_call_argument_slot?(owner, child_slot)
        current = parent
      end
    end

    private def method_body_for_statement_parent(
      statement_index : Int32,
      parent_index_value : Int32,
      parent_index : Array(Int32),
    ) : Int32?
      parent = @nodes[parent_index_value]
      return parent_index_value if parent.kind.method_body? && parent.children.includes?(@nodes[statement_index].ref)
      return nil unless parent.kind.expressions? && parent.children.includes?(@nodes[statement_index].ref)

      method_body_index = parent_index[parent_index_value]
      return nil unless method_body_index >= 0
      method_body = @nodes[method_body_index]
      return nil unless method_body.kind.method_body? && method_body.children.includes?(parent.ref)

      method_body_index
    end

    private def validate_receiver_method_owner!(method_body_index : Int32, parent_index : Array(Int32)) : Nil
      method_index = parent_index[method_body_index]
      reject_owner! unless method_index >= 0
      method = @nodes[method_index]
      method_children = method.children
      unless method.kind.method_def? && method_children.size == 3 &&
             node_for_ref(method_children[0]).kind.method_self_receiver? &&
             node_for_ref(method_children[1]).kind.method_signature? &&
             method_children[2] == @nodes[method_body_index].ref
        reject_owner!
      end

      # The general receiver-method validator has already checked receiver
      # signatures and direct nominal ownership. For a visibility wrapper, use
      # its existing immutable source-authenticated fact instead of repeating
      # a weaker source/owner recognizer here.
      member_index = parent_index[method_index]
      reject_owner! unless member_index >= 0
      member = @nodes[member_index]
      if member.kind.visibility_modifier?
        fact = @visibility_receiver_method_owner_facts[method_index]?
        reject_owner! unless fact && fact.method_ref == method.ref && fact.visibility_ref == member.ref

        nominal_body_index = parent_index[member_index]
        owner_index = if nominal_body_index >= 0
                        parent_index[nominal_body_index]
                      else
                        -1
                      end
        reject_owner! unless nominal_body_index >= 0 && owner_index >= 0 &&
                             fact.not_nil!.nominal_body_ref == @nodes[nominal_body_index].ref &&
                             fact.not_nil!.nominal_owner_ref == @nodes[owner_index].ref &&
                             @nodes[nominal_body_index].kind.nominal_body? &&
                             @nodes[owner_index].kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
                             @nodes[owner_index].children.last? == @nodes[nominal_body_index].ref
      else
        reject_owner! unless member.kind.nominal_body? &&
                             member.children.includes?(method.ref)
        owner_index = parent_index[member_index]
        reject_owner! unless owner_index >= 0 &&
                             @nodes[owner_index].kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
                             @nodes[owner_index].children.last? == member.ref
      end
    end

    private def ordinary_call_argument_slot?(node : SyntaxNode, slot : Int32) : Bool
      return false unless node.kind.call?

      case node.call_form
      when CallForm::ParenthesizedDirect
        slot >= 0
      when CallForm::ReceiverParenthesized
        slot >= 1
      when CallForm::ImplicitArguments
        slot == 0
      else
        false
      end
    end

    private def child_slot!(parent : SyntaxNode, child_ref : NodeRef) : Int32
      slot = parent.children.index(child_ref)
      reject_owner! unless slot
      slot.not_nil!.to_i32
    end

    private def node_for_ref(ref : NodeRef) : SyntaxNode
      index = ref.index
      reject_owner! unless index >= 0 && index < @nodes.size && @nodes[index.to_i32].ref == ref
      @nodes[index.to_i32]
    end

    private def reject_owner! : NoReturn
      raise ArgumentError.new(FAILURE_MESSAGE)
    end
  end
end
