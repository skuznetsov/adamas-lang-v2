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
    private HOSTED_REFUSAL  = "typed failures are outside the native C export slice"
    private PROJECT_REFUSAL = "typed failure lowering requires a captured single-file .adm executable project"

    def self.project_status(origins : ProjectSourceOrigins) : FailureRestrictionProjectPreflight
      first_restriction = nil.as(Tuple(SyntaxTree, SyntaxNode)?)
      origins.origins.each do |origin|
        if restriction = first_restriction(origin.tree)
          first_restriction = {origin.tree, restriction}
          break
        end
      end
      restriction = first_restriction
      return FailureRestrictionProjectPreflight.new(false, nil) unless restriction

      tree, node = restriction
      hosted = !origins.root_origin.tree.root_c_exports.empty?
      typed_mode = !hosted && origins.origin_count == 1 && origins.root_origin.tree.same?(tree) &&
                   origins.root_origin.captured.language_profile.experimental_adamas? &&
                   origins.root_origin.captured.canonical_absolute_path.ends_with?(".adm")
      return FailureRestrictionProjectPreflight.new(true, nil) if typed_mode

      diagnostic = refusal_diagnostic(tree, node, hosted ? HOSTED_REFUSAL : PROJECT_REFUSAL)
      FailureRestrictionProjectPreflight.new(false, diagnostic)
    end

    def self.revision_diagnostic(tree : SyntaxTree) : NativeDiagnostic?
      return nil unless restriction = first_restriction(tree)
      refusal_diagnostic(tree, restriction, tree.root_c_exports.empty? ? PROJECT_REFUSAL : HOSTED_REFUSAL)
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

    private def self.refusal_diagnostic(tree : SyntaxTree, restriction : SyntaxNode, message : String) : NativeDiagnostic
      keyword_span = SourceSpan.new(
        tree.revision,
        restriction.span.start_byte,
        restriction.span.start_byte + "fails".bytesize.to_i64,
      )
      NativeDiagnostic.new(
        NativeDiagnosticCode::UnsupportedSyntax,
        message,
        keyword_span,
      )
    end
  end
end
