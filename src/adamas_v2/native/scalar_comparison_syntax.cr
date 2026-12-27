module AdamasV2
  # Both ordinary scalar expressions and pure contracts follow only the
  # receiver spine. A grouped expression or comparison on the right stays
  # a single operand. Walk iteratively so long chains do not consume stack.
  private module ScalarComparisonSyntax
    def self.comparison?(node : SyntaxNode) : Bool
      node.kind.call? && node.call_form.try(&.operator?) == true &&
        node.name.in?("<", "<=", ">", ">=", "==", "!=")
    end

    def self.spine(tree : SyntaxTree, node : SyntaxNode) : Tuple(Array(NodeRef), Array(String))?
      operands = [] of NodeRef
      operators = [] of String
      while comparison?(node)
        children = node.children
        return nil unless children.size == 2
        operators << node.name.not_nil!
        operands << children.last
        node = tree.resolve(children.first)
      end
      operands << node.ref
      {operands.reverse!, operators.reverse!}
    end
  end
end
