module AdamasV2
  # Validates the immutable three-edge representation and authenticates both
  # delimiter bytes from the source revision that owns the node.
  private class TernaryShapeValidator
    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
    )
    end

    def validate!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      condition = children[0]?
      true_arm = children[1]?
      false_arm = children[2]?
      condition_end = condition.try { |child| @layout.expression_consumed_end(child, @nodes) }
      true_end = true_arm.try { |child| @layout.expression_consumed_end(child, @nodes) }
      unless node.kind.ternary? && children.size == 3 && condition && true_arm && false_arm &&
             condition_end && true_end && valid_expression_child?(condition) &&
             valid_expression_child?(true_arm, allow_transfer: true) && valid_expression_child?(false_arm, allow_transfer: true) &&
             node.name.nil? && node.value.nil? && node.integer_literal.nil? && node.call_form.nil? &&
             node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
             node.visibility.nil? && node.end_span.nil? && node.header_span.nil? && node.block_parameters.empty? &&
             node.span.start_byte == condition.span.start_byte && node.span.end_byte == false_arm.span.end_byte &&
             condition.span.start_byte < condition.span.end_byte && true_arm.span.start_byte < true_arm.span.end_byte &&
             false_arm.span.start_byte < false_arm.span.end_byte &&
             valid_delimiter_gap?(condition_end, true_arm.span.start_byte, '?') &&
             valid_delimiter_gap?(true_end, false_arm.span.start_byte, ':')
        raise ArgumentError.new("Ternary requires three ordered source-owned expression edges and exact '?' / ':' delimiters without metadata")
      end
    end

    private def valid_delimiter_gap?(left_end : Int64, right_start : Int64, delimiter : Char) : Bool
      return false unless left_end < right_start
      token = @layout.skip_complete_syntax_trivia(left_end, right_start)
      return false unless token && token < right_start && @revision.byte_at(token) == delimiter.ord.to_u8
      @layout.skip_complete_syntax_trivia(token + 1, right_start) == right_start
    end

    private def valid_expression_child?(node : SyntaxNode, allow_transfer : Bool = false) : Bool
      node.kind.in?(SyntaxNodeKind::Expressions, SyntaxNodeKind::ExpressionsParen,
        SyntaxNodeKind::NumberLiteral, SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral,
        SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast, SyntaxNodeKind::Var,
        SyntaxNodeKind::Path, SyntaxNodeKind::Call, SyntaxNodeKind::CallWithBlock,
        SyntaxNodeKind::Block, SyntaxNodeKind::Assign, SyntaxNodeKind::OpAssign,
        SyntaxNodeKind::ClassVariable, SyntaxNodeKind::If, SyntaxNodeKind::While,
        SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral, SyntaxNodeKind::SymbolLiteral, SyntaxNodeKind::Require, SyntaxNodeKind::InstanceVariable,
        SyntaxNodeKind::ReadInstanceVar, SyntaxNodeKind::Unless, SyntaxNodeKind::Or,
        SyntaxNodeKind::Return, SyntaxNodeKind::And, SyntaxNodeKind::Ternary,
        SyntaxNodeKind::Not, SyntaxNodeKind::RangeLiteral, SyntaxNodeKind::HashLiteral, SyntaxNodeKind::NonemptyHashLiteral, SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::TupleLiteral,
        SyntaxNodeKind::NonemptyArrayLiteral,
        SyntaxNodeKind::IsAPredicate, SyntaxNodeKind::ShorthandBlock, SyntaxNodeKind::ImplicitBlockReceiver) ||
        (allow_transfer && node.kind.in?(SyntaxNodeKind::Break, SyntaxNodeKind::Next))
    end
  end
end
