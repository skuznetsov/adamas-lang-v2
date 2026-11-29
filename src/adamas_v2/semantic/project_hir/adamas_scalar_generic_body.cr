require "../../frontend/callable_type_formals"

module AdamasV2
  # An unconstrained scalar binder can return a parameter of the same rigid
  # formal. Concrete substitutions cannot establish that declaration fact.
  private module AdamasScalarGenericBody
    def self.issue(tree : SyntaxTree, signature : SyntaxNode, body : SyntaxNode) : Tuple(SyntaxNode, String)?
      return nil unless tree.language_profile.experimental_adamas? && signature.kind.method_signature?
      parts = signature.children.map { |ref| tree.resolve(ref) }
      return nil unless parts.any? { |node| CallableTypeFormals.inline_binder?(node) }

      result = parts.pop
      expression = only_child(tree, body)
      if expression && expression.kind.expressions?
        expression = only_child(tree, expression)
      end
      if expression && expression.kind.return?
        expression = only_child(tree, expression)
      end
      unless expression && expression.kind.var?
        return {expression || body, "explicit scalar generic body must return a parameter of its declared result type"}
      end

      matches = parts.select { |parameter| parameter.kind.method_parameter? && parameter.name == expression.name }
      parameter = matches.first?
      restriction = parameter.try(&.children.first?).try { |ref| tree.resolve(ref) }
      result_name = CallableTypeFormals.bare_name(tree, result)
      unless matches.size == 1 && result_name && restriction && CallableTypeFormals.bare_name(tree, restriction) == result_name
        return {expression, "returned parameter does not have the declared result type variable"}
      end
    end

    private def self.only_child(tree : SyntaxTree, node : SyntaxNode) : SyntaxNode?
      children = node.children
      tree.resolve(children.first) if children.size == 1
    end
  end
end
