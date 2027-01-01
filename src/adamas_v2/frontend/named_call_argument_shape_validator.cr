module AdamasV2
  # Local shape checks for the one-value wrapper introduced by identifier-key
  # call arguments. Independent source ownership is checked separately.
  private class NamedCallArgumentShapeValidator
    @revision : SourceRevision
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision)
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      name = node.name
      name_span = node.name_span
      value = children.first?

      unless input.revision.id == @revision.id && node.kind.named_argument? &&
             children.size == 1 && value && expression_value_kind?(value.kind) &&
             value.span.start_byte < value.span.end_byte && name &&
             @layout.valid_identifier_spelling?(name) && name_span &&
             name_span.start_byte == node.span.start_byte &&
             @layout.span_matches?(name_span, name) &&
             node.span.end_byte == value.span.end_byte &&
             value.span.start_byte > name_span.end_byte &&
             node.value.nil? && node.integer_literal.nil? && node.call_form.nil? &&
             !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
             node.visibility.nil? && node.end_span.nil? && node.header_span.nil? &&
             node.block_parameters.empty?
        raise ArgumentError.new("NamedArgument requires one source-ordered value, exact key span, key-through-value span, and no unrelated metadata")
      end
    end

    # Reuse the common expression boundary so parser admission and the
    # NamedArgument child slot cannot drift. These statement-only forms are
    # admitted by the existing named-value grammar as well.
    private def expression_value_kind?(kind : SyntaxNodeKind) : Bool
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind) ||
        kind.in?(SyntaxNodeKind::Assign, SyntaxNodeKind::Require, SyntaxNodeKind::Return,
          SyntaxNodeKind::Break, SyntaxNodeKind::Next, SyntaxNodeKind::OutArgument)
    end
  end
end
