module AdamasV2
  # Local wrapper shape for a named type argument. Parent ownership is checked
  # separately so this node cannot gain a root annotation slot by itself.
  private class NamedTypeArgumentShapeValidator
    @revision : SourceRevision
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision)
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      name = node.name
      key_span = node.name_span
      value = children.first?

      unless input.revision.id == @revision.id && node.kind.named_type_argument? &&
             children.size == 1 && value && type_value_kind?(value.kind) &&
             name && key_span && @layout.valid_named_type_argument_key?(key_span, name) &&
             key_span.start_byte == node.span.start_byte && value.span.start_byte >= key_span.end_byte &&
             node.span.end_byte == value.span.end_byte &&
             @layout.valid_named_type_argument_layout?(key_span, value.span, node.span) &&
             node.value.nil? && node.integer_literal.nil? && node.call_form.nil? &&
             !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
             node.visibility.nil? && node.end_span.nil? && node.header_span.nil? &&
             node.block_parameters.empty?
        raise ArgumentError.new("NamedTypeArgument requires one source-owned type value, exact key span, key-through-value span, and no unrelated metadata")
      end
    end

    private def type_value_kind?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType, SyntaxNodeKind::GenericType,
        SyntaxNodeKind::UnionType, SyntaxNodeKind::GroupedType, SyntaxNodeKind::TypeOf)
    end
  end
end
