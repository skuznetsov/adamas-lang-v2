module AdamasV2
  private module RespondsToPredicateSyntax
    KEYWORD = "responds_to?"

    def self.first_unowned(revision : SourceRevision, nodes : Array(SyntaxNode)) : SyntaxNode?
      return nil unless nodes.any?(&.kind.responds_to_predicate?)

      layout = SyntaxSourceLayout.new(revision, nodes)
      nodes.find do |node|
        next false unless node.kind.responds_to_predicate?

        receiver, selector = node.children
        !source_owned?(layout, node.span, nodes[receiver.index.to_i32].span, nodes[selector.index.to_i32].span)
      end
    end

    def self.source_owned?(
      layout : SyntaxSourceLayout,
      span : SourceSpan,
      receiver : SourceSpan,
      selector : SourceSpan,
    ) : Bool
      return false unless span.start_byte == receiver.start_byte &&
                          receiver.start_byte < receiver.end_byte &&
                          receiver.end_byte < selector.start_byte &&
                          selector.start_byte < selector.end_byte &&
                          selector.end_byte <= span.end_byte

      dot = layout.skip_complete_syntax_trivia(receiver.end_byte, selector.start_byte)
      return false unless dot && dot < selector.start_byte && layout.span_matches_at?(dot, ".")

      keyword = layout.skip_complete_syntax_trivia(dot + 1, selector.start_byte)
      return false unless keyword

      after_keyword = keyword + KEYWORD.bytesize
      # The lexical index excludes identical bytes in comments or literal text.
      return false unless after_keyword < selector.start_byte &&
                          layout.identifier_token_at?(keyword, after_keyword, KEYWORD) &&
                          layout.operator_token_at?(dot, dot + 1, ".")

      if selector.end_byte == span.end_byte
        return layout.skip_horizontal_only(after_keyword, selector.start_byte) == selector.start_byte
      end

      closing = span.end_byte - 1
      layout.span_matches_at?(after_keyword, "(") &&
        layout.skip_complete_syntax_trivia(after_keyword + 1, selector.start_byte) == selector.start_byte &&
        layout.skip_complete_syntax_trivia(selector.end_byte, closing) == closing &&
        layout.span_matches_at?(closing, ")")
    end
  end
end
