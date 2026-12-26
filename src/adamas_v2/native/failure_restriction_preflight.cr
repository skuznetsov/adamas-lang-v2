require "./project_source_origin"

module AdamasV2
  private class FailureRestrictionNativePreflight
    def self.typed_failure_mode?(origins : ProjectSourceOrigins) : Bool
      tree = origins.root_origin.tree
      tree.language_profile.experimental_adamas? && tree.nodes.any?(&.kind.failure_restriction?)
    end
  end
end
