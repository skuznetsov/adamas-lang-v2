module AdamasV2
  # Validates a bare symbol as one exact source-owned name token. Parent and
  # owner permissions remain the responsibility of their respective validators.
  private class SymbolLiteralShapeValidator
    def initialize(@revision : SourceRevision)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      value = node.value

      unless input.revision.id == @revision.id && node.kind.symbol_literal? && children.empty? &&
             node.name.nil? && value && node.call_form.nil? && node.name_span.nil? &&
             !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
             node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty? &&
             SymbolLiteralSourceShape.valid_span?(@revision, node.span, value)
        raise ArgumentError.new("SymbolLiteral requires one exact source-owned ASCII symbol name and no metadata or children")
      end
    end
  end
end
