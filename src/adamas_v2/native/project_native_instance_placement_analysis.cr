require "./project_native_instance_emission_plan"
require "../semantic/project_native_instance_escape_analysis"
require "../semantic/project_native_instance_taint_analysis"

module AdamasV2
  @[Flags]
  enum ProjectNativeInstanceStackProofGap
    Escape
    FieldEffects
    Observability
    PointerEdges
    RootTransitions
    AllocationFailure
    CollectorEntry
  end

  record ProjectNativeInstancePlacementAssessment,
    escape : ProjectNativeInstanceEscapeFact,
    field_effects : ProjectNativeInstanceTaintSummary,
    layout : ProjectNativeInstanceLayout,
    observability_blocker : ProjectHirNodeHandle?,
    stack_proof_gaps : ProjectNativeInstanceStackProofGap

  # Shadow only. The issued plan supplies both the scoped method IR and the
  # layout. Decisions still need independent proofs before they can affect it.
  class ProjectNativeInstancePlacementAnalysis
    def self.query(
      plan : ProjectNativeInstanceEmissionPlan,
      *,
      max_escape_operations : Int32,
      max_field_operations : Int32,
    ) : Array(ProjectNativeInstancePlacementAssessment)
      unless plan.class == ProjectNativeInstanceEmissionPlan
        raise ArgumentError.new("placement query requires an exact sealed instance emission plan")
      end
      if max_escape_operations < 0 || max_field_operations < 0
        raise ArgumentError.new("placement query budgets must be nonnegative")
      end

      methods = plan.method_irs.select(&.allocation)
      return [] of ProjectNativeInstancePlacementAssessment if methods.empty?

      blocker = observability_blocker(plan)
      methods.map do |ir|
        allocated = plan.class_for(ir.allocation.not_nil!.initializer.not_nil!.klass.type_key)
        escape = ProjectNativeInstanceEscapeAnalysis.query(ir, max_escape_operations)
        fields = ProjectNativeInstanceTaintAnalysis.query(ir, max_field_operations)

        gaps = ProjectNativeInstanceStackProofGap::RootTransitions |
               ProjectNativeInstanceStackProofGap::AllocationFailure |
               ProjectNativeInstanceStackProofGap::CollectorEntry
        gaps |= ProjectNativeInstanceStackProofGap::Escape unless escape.escape.no_escape?
        gaps |= ProjectNativeInstanceStackProofGap::FieldEffects if fields.coverage_gap
        if blocker || !escape.escape.no_escape? || fields.coverage_gap
          gaps |= ProjectNativeInstanceStackProofGap::Observability
        end
        gaps |= ProjectNativeInstanceStackProofGap::PointerEdges unless allocated.reference_fields.empty?
        ProjectNativeInstancePlacementAssessment.new(escape, fields, allocated.layout, blocker, gaps)
      end
    end

    private def self.observability_blocker(plan : ProjectNativeInstanceEmissionPlan) : ProjectHirNodeHandle?
      program = plan.program
      if boundary = program.joined_thread || program.foreign_retention
        return boundary.source
      end

      # A source contribution to an implicit base can add an observer
      # without adding a call to the sealed method body.
      if base = program.inventory.class_for_path(["Object"]) || program.inventory.class_for_path(["Reference"])
        return base.declaration
      end
      # Crystal construction can register finalizers implicitly. Look at
      # every allocated class since allocation frequency can affect collection.
      plan.planned_classes.each do |entry|
        if finalizer = entry.klass.methods.find(&.name.==("finalize"))
          return finalizer.declaration
        end
      end
      nil
    end
  end
end
