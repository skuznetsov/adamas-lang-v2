require "./hosted_cleanup"

module AdamasV2
  # Exercise the scheduler on generated control-flow cases without
  # linking each variant. Hosted clients separately check execution.
  def self.scheduled_lowering_error(snapshot : ParsedSourceSnapshot) : String?
    budget = ProjectNominalIndexBudget.new(
      max_units: 1, max_nodes: 1024_i64, max_require_edges: 1_i64, max_events: 128_i64,
      max_unit_depth: 1, max_ast_depth: 64, max_total_source_bytes: 8192_i64,
    )
    origins = ProjectSourceOrigins.seal(snapshot, budget).as(ProjectSourceOriginsSealed).origins
    SchedulerProgram.lower?(origins).not_nil!
    nil
  rescue ex : NativeBackendAbort
    ex.message.not_nil!
  end
end
