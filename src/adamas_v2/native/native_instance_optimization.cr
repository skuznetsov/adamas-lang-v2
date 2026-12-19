require "./project_native_instance_placement_analysis"

module AdamasV2
  enum NativeInstanceOptimizationMode
    Direct
    EmptySchedule
    ForwardLocalFields
  end

  class NativeInstanceForwardedField
    getter initialization : ProjectNativeInstanceIROperation
    getter leaf : ProjectNativeInstanceMethodIR

    protected def initialize(
      @initialization : ProjectNativeInstanceIROperation,
      @leaf : ProjectNativeInstanceMethodIR,
      @sources : Hash(ProjectNativeInstanceIROperation, ProjectNativeInstanceIROperation),
    )
    end

    def source_for(read : ProjectNativeInstanceIROperation) : ProjectNativeInstanceIROperation
      @sources[read]
    end
  end

  # Key each substitution by the exact caller operation. The same leaf can
  # also be called on returned or aliased objects that must load their field.
  module NativeInstanceOptimizationSchedule
    def self.run(
      plan : ProjectNativeInstanceEmissionPlan,
      mode : NativeInstanceOptimizationMode,
      *,
      max_escape_operations : Int32 = 64,
      max_field_operations : Int32 = 64,
    ) : Hash(ProjectNativeInstanceIROperation, NativeInstanceForwardedField)
      forwards = {} of ProjectNativeInstanceIROperation => NativeInstanceForwardedField
      return forwards unless mode.forward_local_fields?

      assessments = ProjectNativeInstancePlacementAnalysis.query(
        plan,
        max_escape_operations: max_escape_operations,
        max_field_operations: max_field_operations,
      ).to_h { |entry| {entry.escape.scope, entry} }

      plan.method_irs.each do |ir|
        assessment = assessments[ir.method.declaration]?
        next unless assessment && assessment.escape.escape.no_escape? &&
                    assessment.observability_blocker.nil? && assessment.field_effects.coverage_gap.nil?

        # The method seal authenticates the constructor, formal and call
        # literal. Require adjacency independently so a future intervening
        # effect cannot silently extend this pass.
        operations = ir.operations
        next unless operations.size == 4 && ir.reference_tail.nil?
        allocation, initialization, call, returned = operations
        next unless allocation.kind.allocate? && allocation.source == assessment.escape.allocation &&
                    initialization.kind.initialize_field? && initialization.receiver_id == allocation.result_id &&
                    call.kind.call_int32? && call.receiver_id == allocation.result_id &&
                    returned.kind.return_value? && returned.left_id == call.result_id

        field = initialization.field
        target = call.scalar_call.try(&.target)
        next unless field && field.value_type.kind.int32? && target
        # The nested target and the emitted body may be distinct IR objects
        # for the same declaration. Only substitute that exact scalar leaf.
        index = plan.program.method_index?(target.method)
        next unless index
        leaf = plan.program.method_ir_at(index)
        if forward = track_field(allocation, initialization, field, target, leaf, assessment.field_effects.field_accesses)
          forwards[call] = forward
        end
      end
      forwards
    end

    private def self.track_field(
      allocation : ProjectNativeInstanceIROperation,
      initialization : ProjectNativeInstanceIROperation,
      field : ProjectNativeInstanceField,
      target : ProjectNativeInstanceMethodIR,
      leaf : ProjectNativeInstanceMethodIR,
      accesses : Array(ProjectNativeInstanceFieldAccess),
    ) : NativeInstanceForwardedField?
      return if target.reference_tail || leaf.reference_tail || target.allocation || leaf.allocation
      return unless target.method.same?(leaf.method) && target.inventory.same?(leaf.inventory)
      operations = leaf.operations
      nested = target.operations
      return unless operations.size == nested.size && matches?(accesses.first?, allocation, field, initialization)

      # A read is an alias of the stored SSA value. Computing a scalar,
      # even a checked one, never changes the field until the write.
      sources = {} of ProjectNativeInstanceIROperation => ProjectNativeInstanceIROperation
      current = initialization
      cursor = 1
      operations.each_with_index do |op, index|
        source_op = nested[index]
        return unless op.kind == source_op.kind && op.source.source_ref == source_op.source.source_ref
        case op.kind
        when .field_read?, .field_write?
          return unless op.receiver_id == 0 && op.field.try(&.same?(field)) &&
                        matches?(accesses[cursor]?, allocation, field, source_op)
          cursor += 1
          if op.kind.field_write?
            current = op
          else
            sources[op] = current
          end
        when .checked_add_int32?, .wrapping_add_int32?, .wrapping_subtract_int32?
          # The emitter replays arithmetic, including unused checked results.
        when .return_value?
          return unless index == operations.size - 1
        else
          return
        end
      end
      return unless cursor == accesses.size && !sources.empty?
      NativeInstanceForwardedField.new(initialization, leaf, sources)
    end

    private def self.matches?(access : ProjectNativeInstanceFieldAccess?, allocation, field, operation) : Bool
      return false unless access && access.kind == operation.kind
      access.witness == ProjectNativeInstanceFieldWitness.new(allocation.source, field.declaration, operation.source)
    end
  end
end
