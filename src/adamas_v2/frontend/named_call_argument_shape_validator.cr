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

    # The wrapper holds one existing expression, never a declaration, type
    # node, block body, or another NamedArgument wrapper. Keep this list closed
    # so locally well-spanned forged trees cannot widen the grammar.
    private def expression_value_kind?(kind : SyntaxNodeKind) : Bool
      kind.in?(
        SyntaxNodeKind::ExpressionsParen,
        SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::Var,
        SyntaxNodeKind::Call,
        SyntaxNodeKind::Assign,
        SyntaxNodeKind::OpAssign,
        SyntaxNodeKind::ClassVariable,
        SyntaxNodeKind::BoolLiteral,
        SyntaxNodeKind::If,
        SyntaxNodeKind::While,
        SyntaxNodeKind::StringLiteral,
        SyntaxNodeKind::Require,
        SyntaxNodeKind::Path,
        SyntaxNodeKind::InstanceVariable,
        SyntaxNodeKind::ReadInstanceVar,
        SyntaxNodeKind::Unless,
        SyntaxNodeKind::Or,
        SyntaxNodeKind::Return,
        SyntaxNodeKind::And,
        SyntaxNodeKind::Ternary,
        SyntaxNodeKind::NilLiteral,
        SyntaxNodeKind::NilPredicate,
        SyntaxNodeKind::NilableCast,
        SyntaxNodeKind::Cast,
        SyntaxNodeKind::Not,
        SyntaxNodeKind::HashLiteral,
        SyntaxNodeKind::NonemptyHashLiteral,
        SyntaxNodeKind::ArrayLiteral,
        SyntaxNodeKind::TupleLiteral,
        SyntaxNodeKind::NonemptyArrayLiteral,
        SyntaxNodeKind::IsAPredicate,
        SyntaxNodeKind::CharLiteral,
        SyntaxNodeKind::Case,
        SyntaxNodeKind::SymbolLiteral,
        SyntaxNodeKind::ProcLiteral,
        SyntaxNodeKind::Break,
        SyntaxNodeKind::Next,
      )
    end
  end
end
