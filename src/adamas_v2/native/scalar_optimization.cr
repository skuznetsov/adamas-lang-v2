require "./scalar_ir"
require "./scalar_optimization/*"

module AdamasV2
  # Selects the internal pilot schedule for a native scalar C library.
  enum ScalarOptimizationMode
    Direct
    EmptySchedule
    FoldExactUnionTags
  end

  private module ScalarOptimizationSchedule
    PASSES = {ExactUnionTagFold}

    # A result overlay cannot change the source-authenticated tree or the
    # evaluation of tag-test receivers. It lives only for this callable.
    def self.run(tree : ScalarTree, mode : ScalarOptimizationMode) : Hash(NodeRef, Bool)?
      return nil unless tree.allows_local_union?

      passes = mode.fold_exact_union_tags? ? PASSES : Tuple.new
      results = nil
      passes.each do |pass|
        pass.run(tree) do |ref, value|
          (results ||= {} of NodeRef => Bool)[ref] = value
        end
      end
      results
    end
  end
end
