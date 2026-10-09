module AdamasV2
  # Authenticates one raw character leaf against its source bytes. Owner
  # placement remains the responsibility of each parent validator.
  private class CharacterLiteralShapeValidator
    def initialize(@revision : SourceRevision)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      node.span.validate_for!(@revision)
      start_byte = node.span.start_byte.to_i32
      literal = CharacterLiteralSourceShape.read(@revision.bytes, start_byte)
      unless input.revision.id == @revision.id && node.kind.char_literal? && literal &&
             node.span.start_byte == start_byte.to_i64 && node.span.end_byte == literal.finish_byte.to_i64 &&
             input.children.empty? && node.children.empty? && node.name.nil? && node.value == literal.value &&
             node.integer_literal.nil? && node.call_form.nil? && node.name_span.nil? &&
             !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
             node.end_span.nil? && node.header_span.nil? && node.block_parameters.empty?
        raise ArgumentError.new("CharLiteral requires one raw source-matching scalar, exact quote-inclusive span, no children, and no unrelated metadata")
      end
    end
  end
end
