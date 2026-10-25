module AdamasV2
  # Postfix receiver-brace bodies use the shared ordinary expression family.
  private class ReceiverBracePostfixControlBodyValidator
    def valid?(body : SyntaxNode) : Bool
      ExpressionGrammar.ordinary_expression_kind?(body.kind)
    end

    def contains_nested_block_or_callback?(body : SyntaxNode, nodes : Array(SyntaxNode)) : Bool
      pending = [body.ref]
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
  end
end
