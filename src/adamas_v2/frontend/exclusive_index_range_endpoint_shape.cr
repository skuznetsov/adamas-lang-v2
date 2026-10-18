module AdamasV2
  private enum ExclusiveIndexRangeEndpointRole
    Lower
    Upper
  end

  # The range slice admits only a local variable, or the measured
  # lower-variable-plus-integer / upper-variable-minus-integer shape.
  private class ExclusiveIndexRangeEndpointShape
    def self.variable_names(
      node : SyntaxNode,
      role : ExclusiveIndexRangeEndpointRole,
      layout : SyntaxSourceLayout,
      &node_for : NodeRef -> SyntaxNode?
    ) : Array(String)?
      if node.kind.var?
        name = source_variable_name(node, layout)
        return nil unless name
        return [name]
      end

      expected_operator = role.lower? ? "+" : "-"
      return nil unless node.kind.call? && node.name == expected_operator && node.call_form.try(&.operator?) == true
      children = node.children
      return nil unless children.size == 2

      variable = yield children[0]
      integer = yield children[1]
      return nil unless variable
      variable_name = source_variable_name(variable.not_nil!, layout)
      return nil unless variable_name
      return nil unless valid_decimal_operand?(integer)

      [variable_name]
    end

    private def self.source_variable_name(node : SyntaxNode, layout : SyntaxSourceLayout) : String?
      return nil unless node.kind.var?
      name = node.name
      return nil unless name && name != "_" && layout.valid_identifier_spelling?(name) &&
                        layout.span_matches?(node.span, name)

      name
    end

    private def self.valid_decimal_operand?(node : SyntaxNode?) : Bool
      return false unless node && node.not_nil!.kind.number_literal?
      number = node.not_nil!
      payload = number.integer_literal
      return false unless number.children.empty? && number.name.nil? && payload && payload.not_nil!.kind.decimal? && payload.not_nil!.value.is_a?(Int64)

      spelling = payload.not_nil!.raw_spelling
      decoded = DecimalBareInt64Literal.inspect(spelling)
      decoded.status.valid? && decoded.value == payload.not_nil!.value.as(Int64) &&
        number.value == decoded.normalized_value
    end
  end
end
