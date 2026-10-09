module AdamasV2
  # Authenticates the marker leaf against the exact source token. Signature
  # layout and nominal ownership are checked by their respective validators.
  private class MethodKeywordSeparatorShapeValidator
    def initialize(@revision : SourceRevision)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      node.span.validate_for!(@revision)
      unless input.revision.id == @revision.id && node.kind.method_keyword_separator? &&
             node.span.end_byte == node.span.start_byte + 1 &&
             @revision.byte_at(node.span.start_byte) == '*'.ord.to_u8 &&
             input.children.empty? && node.children.empty? && node.name.nil? && node.value.nil? &&
             node.integer_literal.nil? && node.call_form.nil? && node.name_span.nil? &&
             !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
             node.end_span.nil? && node.header_span.nil? && node.block_parameters.empty?
        raise ArgumentError.new("MethodKeywordSeparator requires one exact source '*' token, no payload, and no children")
      end
    end
  end
end
