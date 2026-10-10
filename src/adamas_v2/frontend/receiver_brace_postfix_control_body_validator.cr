module AdamasV2
  # The only brace-body expansion admitted for postfix control conditions.
  # Ordinary Call bodies remain governed by the existing expression grammar.
  private class ReceiverBracePostfixControlBodyValidator
    def valid?(body : SyntaxNode, parameter_name : String, nodes : Array(SyntaxNode)) : Bool
      return !contains_nested_block_or_callback?(body, nodes) if body.kind.call?
      return false unless body.kind.and?

      operands = body.children
      return false unless operands.size == 2

      first = nodes[operands[0].index.to_i32]?
      second = nodes[operands[1].index.to_i32]?
      return false unless first && second
      comparison?(first, ">=", parameter_name, nodes) && comparison?(second, "<=", parameter_name, nodes)
    end

    def contains_nested_block_or_callback?(body : SyntaxNode, nodes : Array(SyntaxNode)) : Bool
      pending = body.children.dup
      visited = Array(Bool).new(nodes.size, false)
      until pending.empty?
        ref = pending.pop
        index = ref.index
        return true unless index >= 0 && index < nodes.size
        node_index = index.to_i32
        return true if visited[node_index]
        visited[node_index] = true
        node = nodes[node_index]?
        return true unless node && node.ref == ref
        return true if node.kind.block? || node.kind.call_with_block?

        node.children.each { |child| pending << child }
      end
      false
    end

    private def comparison?(node : SyntaxNode, operator : String, parameter_name : String, nodes : Array(SyntaxNode)) : Bool
      return false unless node.kind.call? && node.call_form == CallForm::Operator && node.name == operator

      children = node.children
      return false unless children.size == 2
      left = nodes[children[0].index.to_i32]?
      literal = nodes[children[1].index.to_i32]?
      return false unless left && literal && left.kind.var? && left.name == parameter_name

      payload = literal.integer_literal
      literal.kind.number_literal? && payload.try(&.kind.hex_u_int8?) == true
    end
  end
end
