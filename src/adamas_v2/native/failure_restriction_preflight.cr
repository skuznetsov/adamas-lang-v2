require "./project_source_origin"

module AdamasV2
  private class FailureRestrictionNativePreflight
    REFUSAL_MESSAGE = "typed failure restrictions are not supported by native lowering yet"

    def self.project_diagnostic(origins : ProjectSourceOrigins) : NativeDiagnostic?
      origins.origins.each do |origin|
        if diagnostic = tree_diagnostic(origin.tree)
          return diagnostic
        end
      end
      nil
    end

    private def self.tree_diagnostic(tree : SyntaxTree) : NativeDiagnostic?
      return nil unless tree.language_profile.experimental_adamas?

      first_restriction = nil.as(SyntaxNode?)
      tree.nodes.each do |node|
        next unless node.kind.failure_restriction?
        if first_restriction.nil? || node.span.start_byte < first_restriction.not_nil!.span.start_byte
          first_restriction = node
        end
      end
      return nil unless restriction = first_restriction

      keyword_span = SourceSpan.new(
        tree.revision,
        restriction.span.start_byte,
        restriction.span.start_byte + "fails".bytesize.to_i64,
      )
      NativeDiagnostic.new(
        NativeDiagnosticCode::UnsupportedSyntax,
        REFUSAL_MESSAGE,
        keyword_span,
      )
    end
  end
end
