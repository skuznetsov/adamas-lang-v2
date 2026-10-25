module AdamasV2
  # GenericApplication shares delimiter layout with GenericType while keeping
  # its expression root, payload, and type-child grammar independently sealed.
  private class GenericApplicationShapeValidator
    @layout : SyntaxSourceLayout

    def initialize(revision : SourceRevision)
      @layout = SyntaxSourceLayout.new(revision)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      base = children.first?
      arguments = children.size > 1 ? children[1..] : [] of SyntaxNode
      unless node.name.nil? && node.value.nil? && node.integer_literal.nil? &&
             node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute &&
             !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
             base && base.kind.path? && !base.path_is_absolute && children.size >= 2 &&
             arguments.all? { |argument| argument.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType,
               SyntaxNodeKind::GenericType, SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType,
               SyntaxNodeKind::TypeOf) } &&
             @layout.valid_generic_type_layout?(base.span, arguments.map(&.span), node.span)
        raise ArgumentError.new("GenericApplication requires one relative Path base, ordered type arguments, and exact generic delimiters")
      end
    end
  end
end
