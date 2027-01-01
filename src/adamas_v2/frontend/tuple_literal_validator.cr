module AdamasV2
  # Rechecks tuple child order and separator ownership against scanner events
  # from the exact source revision used by the syntax tree.
  private class TupleLiteralValidator
    def initialize(
      @revision : SourceRevision,
      @source_index : DelimitedListSourceIndex,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
    )
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      validate_node!(input.node, input.children, input.revision, strict_case_tuple: false)
    end

    # Tuple conditions under a direct TupleLiteral case subject use Crystal's
    # narrower case-header tuple grammar. Reuse the same scanner-backed child
    # ownership checks as ordinary tuples, but disallow a trailing comma and
    # line breaks before commas or the closing brace.
    def validate_case_tuple_condition!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      validate_node!(node, children, @revision, strict_case_tuple: true)
    end

    private def validate_node!(
      node : SyntaxNode,
      children : Array(SyntaxNode),
      revision : SourceRevision,
      strict_case_tuple : Bool,
    ) : Nil
      refs = node.children
      node.span.validate_for!(@revision)
      tuple_pattern = node.kind.tuple_pattern?

      unless revision.id == @revision.id && node.kind.in?(SyntaxNodeKind::TupleLiteral, SyntaxNodeKind::TuplePattern) &&
             valid_metadata_absence?(node) &&
             !children.empty? && children.size == refs.size &&
             children.each_with_index.all? { |child, index| child.ref == refs[index] && tuple_element_kind?(child.kind, tuple_pattern) } &&
             (!strict_case_tuple || node.kind.tuple_literal?) &&
             (!tuple_pattern || children.any?(&.kind.wildcard_pattern?))
        if node.kind.tuple_literal?
          raise ArgumentError.new("TupleLiteral requires one or more ordered expression children and no metadata")
        end
        raise ArgumentError.new("TuplePattern requires ordered admitted children and no metadata")
      end

      previous_end = node.span.start_byte
      children.each do |child|
        child.span.validate_for!(@revision)
        consumed_end = child_consumed_end(child, tuple_pattern)
        unless consumed_end && child.span.start_byte >= previous_end && child.span.start_byte < child.span.end_byte &&
               child.span.end_byte < node.span.end_byte && consumed_end <= node.span.end_byte - 1
          raise ArgumentError.new("#{node.kind} children must be nonempty, source ordered, and contained by its braces")
        end
        previous_end = consumed_end
      end

      first = children.first
      last = children.last
      closing_start = node.span.end_byte - 1
      valid_span = node.span.start_byte < closing_start
      valid_braces = valid_span && @source_index.valid_brace_pair?(node.span.start_byte, closing_start)
      valid_leading_gap = valid_braces && @source_index.trivia_corridor?(node.span.start_byte + 1, first.span.start_byte)
      valid_child_gaps = valid_leading_gap && valid_child_gaps?(children, tuple_pattern)
      last_end = child_consumed_end(last, tuple_pattern)
      valid_trailing_gap = if tuple_pattern || strict_case_tuple
                             valid_child_gaps && last_end && @layout.skip_horizontal_only(last_end, closing_start) == closing_start
                           else
                             valid_child_gaps && last_end && valid_trailing_gap?(last_end, closing_start)
                           end
      unless valid_trailing_gap
        raise ArgumentError.new("#{node.kind} requires source-owned braces and exact comma/trivia gaps")
      end
    end

    private def valid_metadata_absence?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? &&
        node.multi_assignment_layout.nil? && node.external_parameter_name.nil? && node.float_literal.nil? &&
        node.block_parameters.empty?
    end

    private def tuple_element_kind?(kind : SyntaxNodeKind, tuple_pattern : Bool) : Bool
      return true if tuple_pattern && kind.wildcard_pattern?
      return false if kind.in?(SyntaxNodeKind::TuplePattern, SyntaxNodeKind::WildcardPattern)
      DelimitedExpressionGrammar.element_kind?(kind)
    end

    private def valid_child_gaps?(children : Array(SyntaxNode), tuple_pattern : Bool) : Bool
      return true if children.size == 1

      children.each_cons(2).all? do |pair|
        consumed_end = child_consumed_end(pair[0], tuple_pattern)
        # comma_gap? rejects line breaks before the separator and admits
        # newline trivia after it, matching the pinned tuple-pattern header.
        consumed_end && @source_index.comma_gap?(consumed_end, pair[1].span.start_byte, trailing: false)
      end
    end

    private def child_consumed_end(node : SyntaxNode, tuple_pattern : Bool) : Int64?
      if tuple_pattern && node.kind.wildcard_pattern?
        return nil unless node.span.end_byte - node.span.start_byte == 1 &&
                          @layout.valid_discard_target_token?(node.span)
        return node.span.end_byte
      end
      expression_consumed_end(node)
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
