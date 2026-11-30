module AdamasV2
  private class NotNodeShapeValidator
    def initialize(@revision : SourceRevision, @layout : SyntaxSourceLayout)
    end

    def validate!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      operand = children.first?
      unless node.kind.not? && children.size == 1 && operand && valid_operand_kind?(operand.kind) &&
             node.name.nil? && node.value.nil? && node.integer_literal.nil? && node.call_form.nil? &&
             node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
             node.visibility.nil? && node.end_span.nil? && node.header_span.nil? &&
             node.span.start_byte < operand.span.start_byte && operand.span.start_byte < operand.span.end_byte &&
             node.span.end_byte == operand.span.end_byte &&
             @layout.valid_prefix_not_token?(node.span.start_byte) &&
             @revision.byte_at(node.span.start_byte) == '!'.ord.to_u8 &&
             @layout.skip_complete_syntax_trivia(node.span.start_byte + 1, operand.span.start_byte) == operand.span.start_byte
        raise ArgumentError.new("Not requires one source-owned prefix token and one admitted operand without metadata")
      end
    end

    private def valid_operand_kind?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::ExpressionsParen,
        SyntaxNodeKind::NumberLiteral, SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral,
        SyntaxNodeKind::SymbolLiteral,
        SyntaxNodeKind::Var, SyntaxNodeKind::Path, SyntaxNodeKind::Call, SyntaxNodeKind::CallWithBlock,
        SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral, SyntaxNodeKind::ClassVariable, SyntaxNodeKind::InstanceVariable,
        SyntaxNodeKind::ReadInstanceVar, SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast,
        SyntaxNodeKind::If, SyntaxNodeKind::While, SyntaxNodeKind::Unless, SyntaxNodeKind::Not,
        SyntaxNodeKind::IsAPredicate, SyntaxNodeKind::RespondsToPredicate, SyntaxNodeKind::TryPropagation,
        SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::RegexLiteral)
    end
  end
end
