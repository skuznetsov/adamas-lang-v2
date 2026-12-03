require "./project_source_origin"

module AdamasV2
  private class FailureRestrictionProjectPreflight
    getter typed_failure_mode : Bool
    getter diagnostic : NativeDiagnostic?

    def initialize(@typed_failure_mode : Bool, @diagnostic : NativeDiagnostic?)
      raise ArgumentError.new("failure restriction preflight requires one clear outcome") if @typed_failure_mode && @diagnostic
    end
  end

  private class FailureRestrictionNativePreflight
    def self.project_status(origins : ProjectSourceOrigins) : FailureRestrictionProjectPreflight
      # Source sealing admits the experimental profile only for an isolated .adm root.
      tree = origins.root_origin.tree
      return FailureRestrictionProjectPreflight.new(false, nil) unless restriction = first_restriction(tree)
      return FailureRestrictionProjectPreflight.new(true, nil) if tree.root_c_exports.empty?
      FailureRestrictionProjectPreflight.new(false, hosted_diagnostic(tree, restriction))
    end

    private def self.first_restriction(tree : SyntaxTree) : SyntaxNode?
      return nil unless tree.language_profile.experimental_adamas?

      first = nil.as(SyntaxNode?)
      tree.nodes.each do |node|
        next unless node.kind.failure_restriction?
        if first.nil? || node.span.start_byte < first.not_nil!.span.start_byte
          first = node
        end
      end
      first
    end

    private def self.hosted_diagnostic(tree : SyntaxTree, restriction : SyntaxNode) : NativeDiagnostic
      keyword_span = SourceSpan.new(
        tree.revision,
        restriction.span.start_byte,
        restriction.span.start_byte + "fails".bytesize.to_i64,
      )
      NativeDiagnostic.new(
        NativeDiagnosticCode::UnsupportedSyntax,
        "typed failures are outside the native C export slice",
        keyword_span,
      )
    end
  end
end
