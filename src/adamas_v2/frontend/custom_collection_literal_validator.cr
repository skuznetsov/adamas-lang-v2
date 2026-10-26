module AdamasV2
  # Authenticates the type head and existing brace-literal body without
  # taking ownership of the body's delimiters or element separators.
  private class CustomCollectionLiteralValidator
    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
    )
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      refs = node.children
      node.span.validate_for!(@revision)
      node.ref.owner.validate_for!(@revision)

      unless input.revision.id == @revision.id && node.kind.custom_collection_literal? &&
             valid_metadata_absence?(node) && children.size == 2 && refs.size == 2 &&
             children.each_with_index.all? { |child, index|
               child.ref.owner == node.ref.owner && child.ref == refs[index]
             }
        raise ArgumentError.new("CustomCollectionLiteral requires an ordered type head and brace body with no metadata")
      end

      head = children[0]
      body = children[1]
      head.span.validate_for!(@revision)
      body.span.validate_for!(@revision)
      head.ref.owner.validate_for!(@revision)
      body.ref.owner.validate_for!(@revision)

      unless head.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType) &&
             body.kind.in?(SyntaxNodeKind::TupleLiteral, SyntaxNodeKind::NonemptyHashLiteral) &&
             head.span.start_byte == node.span.start_byte &&
             head.span.end_byte <= body.span.start_byte &&
             body.span.end_byte == node.span.end_byte &&
             @layout.valid_custom_collection_literal_layout?(node, head, body)
        raise ArgumentError.new("CustomCollectionLiteral requires a source-owned Path/GenericType head and existing brace-literal body")
      end
    end

    private def valid_metadata_absence?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.float_literal.nil? &&
        node.external_parameter_name.nil? && node.header_span.nil? && node.multi_assignment_layout.nil? &&
        node.block_parameters.empty?
    end
  end
end
