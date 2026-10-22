module AdamasV2
  # Keeps the independent Yield leaf-shape check. Exception clause shape is
  # owned exclusively by ExceptionHandlerShapeValidator.
  private class YieldShapeValidator
    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      unless node.kind.yield? && input.children.empty? && plain_leaf?(node) &&
             node.header_span.nil? && node.end_span.nil? && node.name.nil? && node.value.nil?
        raise ArgumentError.new("Yield requires an exact payload-free leaf")
      end
    end

    private def plain_leaf?(node : SyntaxNode) : Bool
      node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute && !node.is_struct &&
        !node.is_abstract && node.visibility.nil? && node.integer_literal.nil? && node.block_parameters.empty?
    end
  end
end
