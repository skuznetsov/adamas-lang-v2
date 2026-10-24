module AdamasV2
  # Rechecks nonempty-array child order and separators against scanner events
  # from the exact source revision used by the syntax tree.
  private class NonemptyArrayLiteralValidator
    def initialize(
      @revision : SourceRevision,
      @source_index : DelimitedListSourceIndex,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
    )
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      refs = node.children
      node.span.validate_for!(@revision)

      unless input.revision.id == @revision.id && node.kind.nonempty_array_literal? &&
             valid_metadata_absence?(node) && !children.empty? && children.size == refs.size &&
             children.each_with_index.all? { |child, index| child.ref == refs[index] && expression_kind?(child.kind) }
        raise ArgumentError.new("NonemptyArrayLiteral requires one or more ordered expression children and no metadata")
      end

      previous_end = node.span.start_byte
      children.each do |child|
        child.span.validate_for!(@revision)
        consumed_end = expression_consumed_end(child)
        unless consumed_end && child.span.start_byte >= previous_end && child.span.start_byte < child.span.end_byte &&
               child.span.end_byte < node.span.end_byte && consumed_end <= node.span.end_byte - 1
          raise ArgumentError.new("NonemptyArrayLiteral children must be nonempty, source ordered, and contained by its brackets")
        end
        previous_end = consumed_end
      end

      first = children.first
      last = children.last
      closing_start = node.span.end_byte - 1
      valid_span = node.span.start_byte < closing_start
      valid_brackets = valid_span && @source_index.valid_bracket_pair?(node.span.start_byte, closing_start)
      valid_leading_gap = valid_brackets && @source_index.trivia_corridor?(node.span.start_byte + 1, first.span.start_byte)
      valid_child_gaps = valid_leading_gap && valid_child_gaps?(children)
      last_end = expression_consumed_end(last)
      valid_trailing_gap = valid_child_gaps && last_end && valid_trailing_gap?(last_end, closing_start)
      unless valid_trailing_gap
        raise ArgumentError.new("NonemptyArrayLiteral requires source-owned brackets and exact comma/trivia gaps")
      end
    end

    private def valid_metadata_absence?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty?
    end

    private def expression_kind?(kind : SyntaxNodeKind) : Bool
      kind.in?(
        SyntaxNodeKind::Expressions, SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::Var, SyntaxNodeKind::Call, SyntaxNodeKind::CallWithBlock, SyntaxNodeKind::ClassVariable,
        SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral, SyntaxNodeKind::SymbolLiteral, SyntaxNodeKind::NilPredicate,
        SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast, SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral,
        SyntaxNodeKind::Path, SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::ReadInstanceVar,
        SyntaxNodeKind::Or, SyntaxNodeKind::And, SyntaxNodeKind::Ternary, SyntaxNodeKind::Not,
        SyntaxNodeKind::HashLiteral, SyntaxNodeKind::NonemptyHashLiteral, SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::TupleLiteral,
        SyntaxNodeKind::NonemptyArrayLiteral, SyntaxNodeKind::TypedLocalDeclaration,
        SyntaxNodeKind::IsAPredicate, SyntaxNodeKind::RangeLiteral, SyntaxNodeKind::ShorthandBlock,
        SyntaxNodeKind::ImplicitBlockReceiver, SyntaxNodeKind::ProcLiteral, SyntaxNodeKind::ProcLiteralArrow,
        SyntaxNodeKind::OpAssign
      )
    end

    private def valid_child_gaps?(children : Array(SyntaxNode)) : Bool
      return true if children.size == 1

      children.each_cons(2).all? do |pair|
        consumed_end = expression_consumed_end(pair[0])
        consumed_end && @source_index.comma_gap?(consumed_end, pair[1].span.start_byte, trailing: false)
      end
    end

    private def expression_consumed_end(node : SyntaxNode) : Int64?
      consumed_end = @layout.expression_consumed_end(node, @nodes)
      return nil unless consumed_end && node.span.end_byte <= consumed_end && consumed_end <= @revision.byte_size
      consumed_end
    end

    private def valid_trailing_gap?(start_byte : Int64, finish_byte : Int64) : Bool
      @source_index.comma_gap?(start_byte, finish_byte, trailing: true)
    end
  end
end
