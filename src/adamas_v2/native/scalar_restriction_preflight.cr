require "./project_source_origin"

module AdamasV2
  private class ScalarRestrictionNativePreflight
    def self.required?(origins : ProjectSourceOrigins) : Bool
      origins.origins.any? do |origin|
        tree = origin.tree
        tree.language_profile.experimental_adamas? && tree.nodes.any? do |node|
          node.kind.failure_restriction? || node.kind.no_alloc_restriction?
        end
      end
    end
  end
end
