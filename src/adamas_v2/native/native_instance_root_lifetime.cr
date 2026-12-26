require "./project_native_instance_placement_analysis"
require "./native_instance_graph_lifetime"

module AdamasV2
  # Main is a straight-line stream of sealed operations. Compute lifetimes in
  # logical slots first, including virtual members of partially lowered graphs.
  # The layout maps these generation identities to physical slots later.
  class NativeInstanceRootLifetime
    def self.releases(plan : ProjectNativeInstanceEmissionPlan, *,
                      max_choice_visits : Int32 = NativeInstanceGraphLifetime::MAX_CHOICE_VISITS) : Hash(Int32, Array(Int32))?
      analyze(plan, max_choice_visits: max_choice_visits).try(&.releases)
    end

    def self.analyze(plan : ProjectNativeInstanceEmissionPlan, *,
                     projection : Array(Int32?)? = nil,
                     partial : Hash(ProjectNativeInstanceMethodIR, Set(Int32))? = nil,
                     max_choice_visits : Int32 = NativeInstanceGraphLifetime::MAX_CHOICE_VISITS) : NativeInstanceRootSchedule?
      return unless plan.runtime_facts.clears_roots_after_last_use?
      return if ProjectNativeInstancePlacementAnalysis.implicit_observer(plan)
      if plan.runtime_facts.tracks_graph_lifetimes?
        if graph = NativeInstanceGraphLifetime.analyze(plan, projection: projection, partial: partial, max_choice_visits: max_choice_visits)
          return graph
        end
      end
      NativeInstanceRootComponents.build(plan).try(&.releases).try { |releases| NativeInstanceRootSchedule.new(releases) }
    end
  end
end
