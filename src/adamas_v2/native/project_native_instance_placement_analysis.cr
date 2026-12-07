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
  end

  record ProjectNativeInstancePlacementAssessment,
    escape : ProjectNativeInstanceEscapeFact,
    field_effects : ProjectNativeInstanceTaintSummary,
    layout : ProjectNativeInstanceLayout,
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

      plan.method_irs.compact_map do |ir|
        next unless allocation = ir.allocation
        layout = plan.class_for(allocation.initializer.not_nil!.klass.type_key).layout
        escape = ProjectNativeInstanceEscapeAnalysis.query(ir, max_escape_operations)
        fields = ProjectNativeInstanceTaintAnalysis.query(ir, max_field_operations)

        gaps = ProjectNativeInstanceStackProofGap::Observability |
               ProjectNativeInstanceStackProofGap::PointerEdges |
               ProjectNativeInstanceStackProofGap::RootTransitions
        gaps |= ProjectNativeInstanceStackProofGap::Escape unless escape.escape.no_escape?
        gaps |= ProjectNativeInstanceStackProofGap::FieldEffects if fields.coverage_gap
        ProjectNativeInstancePlacementAssessment.new(escape, fields, layout, gaps)
      end
    end
  end
end
