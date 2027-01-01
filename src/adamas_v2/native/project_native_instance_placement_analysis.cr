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
    MultipleAllocations
  end

  # A proposed slot layout for all calls to one method in one sealed plan.
  # The caller still needs an authorized ABI and allocator effect proof.
  class ProjectNativeInstanceStackRootProjection
    getter plan : ProjectNativeInstanceEmissionPlan
    getter method_ir : ProjectNativeInstanceMethodIR
    getter root_slot_count : Int32
    @slots : Array(Int32?)

    private def initialize(
      @plan : ProjectNativeInstanceEmissionPlan,
      @method_ir : ProjectNativeInstanceMethodIR,
      @retired_calls : Array(ProjectNativeInstanceInvocation),
    )
      retired_slots = @retired_calls.map { |call| @plan.invocation_root_slot(call.result_id).not_nil! }.to_set
      @root_slot_count = 0
      @slots = Array(Int32?).new(@plan.root_slot_count) do |slot|
        next if retired_slots.includes?(slot)
        @root_slot_count += 1
        @root_slot_count - 1
      end
    end

    protected def self.issue(
      plan : ProjectNativeInstanceEmissionPlan,
      method_ir : ProjectNativeInstanceMethodIR,
    ) : ProjectNativeInstanceStackRootProjection?
      calls = plan.program.invocations.select { |call| call.method_ir.method.same?(method_ir.method) }
      return if calls.empty? || calls.any? { |call| !call.method_ir.same?(method_ir) }
      new(plan, method_ir, calls)
    end

    def retired_calls : Array(ProjectNativeInstanceInvocation)
      @retired_calls.dup
    end

    # A retained slot's new index is also its live prefix size before allocation.
    def projected_slot(original_slot : Int32) : Int32?
      raise IndexError.new if original_slot < 0
      @slots[original_slot]
    end
  end

  record ProjectNativeInstancePlacementAssessment,
    escape : ProjectNativeInstanceEscapeFact,
    field_effects : ProjectNativeInstanceTaintSummary,
    layout : ProjectNativeInstanceLayout,
    observability_blocker : ProjectHirNodeHandle?,
    stack_proof_gaps : ProjectNativeInstanceStackProofGap,
    root_projection : ProjectNativeInstanceStackRootProjection?,
    escapes : Array(ProjectNativeInstanceEscapeFact)

  # Shadow only. The issued plan supplies both the scoped method IR and the
  # layout. Decisions still need independent proofs before they can affect it.
  class ProjectNativeInstancePlacementAnalysis
    def self.query(
      plan : ProjectNativeInstanceEmissionPlan,
      *,
      max_escape_operations : Int32?,
      max_field_operations : Int32?,
    ) : Array(ProjectNativeInstancePlacementAssessment)
      unless plan.class == ProjectNativeInstanceEmissionPlan
        raise ArgumentError.new("placement query requires an exact sealed instance emission plan")
      end
      if (max_escape_operations && max_escape_operations < 0) || (max_field_operations && max_field_operations < 0)
        raise ArgumentError.new("placement query budgets must be nonnegative")
      end

      # Retiring the wrong slot could discard a returned reference.
      plan.validate_root_slots!
      methods = plan.method_irs.select(&.allocation)
      return [] of ProjectNativeInstancePlacementAssessment if methods.empty?

      effects = plan.runtime_facts.allocation_effects
      runtime_gaps = ProjectNativeInstanceStackProofGap::None
      if effects.process_root_lifetime? || effects.last_use_root_lifetime?
        runtime_gaps |= ProjectNativeInstanceStackProofGap::RootTransitions
      end
      runtime_gaps |= ProjectNativeInstanceStackProofGap::AllocationFailure if effects.null_trap_before_initialization?
      runtime_gaps |= ProjectNativeInstanceStackProofGap::CollectorEntry if effects.may_collect?

      blocker = observability_blocker(plan)
      methods.map do |ir|
        classes = [] of ProjectNativeInstancePlannedClass
        ir.each_allocation { |_, klass| classes << plan.class_for(klass.type_key) }
        limit = default_operation_limit(ir)
        escapes = ProjectNativeInstanceEscapeAnalysis.query_all(ir, max_escape_operations || limit)
        escape = escapes.first
        fields = ProjectNativeInstanceTaintAnalysis.query(ir, max_field_operations || limit)

        gaps = ProjectNativeInstanceStackProofGap::None
        all_local = escapes.all?(&.escape.no_escape?)
        gaps |= ProjectNativeInstanceStackProofGap::Escape unless all_local
        # Retiring a caller root requires a whole-block proof for every allocation.
        gaps |= ProjectNativeInstanceStackProofGap::MultipleAllocations if escapes.size > 1
        gaps |= ProjectNativeInstanceStackProofGap::FieldEffects if fields.coverage_gap
        if blocker || !all_local || fields.coverage_gap
          gaps |= ProjectNativeInstanceStackProofGap::Observability
        end
        gaps |= ProjectNativeInstanceStackProofGap::PointerEdges unless classes.all?(&.reference_fields.empty?)
        projection = ProjectNativeInstanceStackRootProjection.issue(plan, ir) if gaps == ProjectNativeInstanceStackProofGap::None
        ProjectNativeInstancePlacementAssessment.new(escape, fields, classes.first.layout, blocker, gaps | runtime_gaps, projection, escapes)
      end
    end

    # Keep the original ceiling for existing method shapes. Multiple link
    # guards pay for every source arm and every feasible projected path. A
    # call pays for the whole body of the called method, so a method that
    # calls more than single field reads needs more.
    private def self.default_operation_limit(ir : ProjectNativeInstanceMethodIR) : Int32
      seen = false
      return 1024 if ir.operations.any? do |op|
                       target = op.scalar_call.try(&.target)
                       target && target.int32_body? && !target.projected_scalar_read
                     end
      ir.operations.each do |op|
        if choice = op.return_choice || op.scalar_call.try(&.choice)
          return 256 if seen || choice.then_choice || choice.else_choice
          seen = true
        end
      end
      64
    end

    private def self.observability_blocker(plan : ProjectNativeInstanceEmissionPlan) : ProjectHirNodeHandle?
      program = plan.program
      if boundary = program.joined_thread || program.foreign_retention
        return boundary.source
      end
      implicit_observer(plan)
    end

    def self.implicit_observer(plan : ProjectNativeInstanceEmissionPlan) : ProjectHirNodeHandle?
      program = plan.program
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
