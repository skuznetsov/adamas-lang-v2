module AdamasV2
  # Authenticates the source frame and immediate child geometry for prefix
  # While/Until nodes. The source index discovers both keywords and their
  # matching end from the same complete lexical code scope.
  private class PrefixLoopSourceShapeValidator
    @revision : SourceRevision
    @layout : SyntaxSourceLayout
    @nodes : Array(SyntaxNode)
    @source_index : IfChainSourceIndex

    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
      @source_index : IfChainSourceIndex,
    )
    end

    def valid_loop?(node : SyntaxNode) : Bool
      spelling = if node.kind.while?
                   "while"
                 elsif node.kind.until?
                   "until"
                 else
                   return false
                 end

      fact = @source_index.prefix_loop_at(node.span.start_byte)
      return false unless fact && fact.kind == spelling &&
                          fact.start_byte == node.span.start_byte &&
                          fact.keyword_end_byte == fact.start_byte + spelling.bytesize.to_i64 &&
                          fact.end_end_byte - fact.end_start_byte == "end".bytesize.to_i64 &&
                          node.span.end_byte == fact.end_end_byte &&
                          fact.start_byte < fact.keyword_end_byte &&
                          fact.keyword_end_byte <= fact.end_start_byte &&
                          fact.end_start_byte < fact.end_end_byte

      scope_start, scope_end = fact.code_scope_id
      return false unless scope_start <= fact.start_byte && fact.end_end_byte <= scope_end &&
                          @layout.keyword_matches_at?(fact.start_byte, spelling) &&
                          @layout.keyword_matches_at?(fact.end_start_byte, "end")

      return false unless node.children.size == 2 && plain_loop_node?(node)
      condition = node_for(node.children[0])
      body = node_for(node.children[1])
      condition_consumed_end = condition.try { |candidate| @layout.expression_consumed_end(candidate, @nodes) }
      body_consumed_end = body.try { |candidate| @layout.expression_consumed_end(candidate, @nodes) }
      return false unless condition && body && condition_consumed_end && body_consumed_end && condition.ref != body.ref &&
                          condition.span.end_byte <= condition_consumed_end && condition_consumed_end <= body.span.start_byte &&
                          condition.span.start_byte >= fact.keyword_end_byte &&
                          condition.span.start_byte < condition.span.end_byte &&
                          condition.span.end_byte <= body.span.start_byte &&
                          body.span.start_byte >= fact.keyword_end_byte &&
                          body_consumed_end <= fact.end_start_byte &&
                          condition.span.start_byte >= scope_start && body_consumed_end <= scope_end &&
                          @layout.skip_complete_syntax_trivia(fact.keyword_end_byte, condition.span.start_byte) == condition.span.start_byte

      if body.kind.nop?
        return empty_body_at_end?(body, fact.end_start_byte) &&
          @layout.complete_statement_separator_gap?(condition_consumed_end, fact.end_start_byte)
      end

      body.span.start_byte < body.span.end_byte &&
        @layout.complete_statement_separator_gap?(condition_consumed_end, body.span.start_byte) &&
        @layout.skip_complete_control_separators(body_consumed_end, fact.end_start_byte) == fact.end_start_byte
    end

    private def plain_loop_node?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? &&
        node.block_parameters.empty?
    end

    private def empty_body_at_end?(body : SyntaxNode, end_start_byte : Int64) : Bool
      body.children.empty? && body.name.nil? && body.value.nil? && body.call_form.nil? &&
        body.name_span.nil? && !body.path_is_absolute && !body.is_struct && !body.is_abstract &&
        body.visibility.nil? && body.end_span.nil? && body.integer_literal.nil? &&
        body.header_span.nil? && body.block_parameters.empty? &&
        body.span.start_byte == end_start_byte && body.span.end_byte == end_start_byte
    end

    private def node_for(ref : NodeRef) : SyntaxNode?
      index = ref.index.to_i32
      return nil if index < 0 || index >= @nodes.size
      node = @nodes[index]?
      node if node && node.ref == ref
    end
  end
end
