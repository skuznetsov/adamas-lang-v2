require "./project_native_instance_placement_analysis"

module AdamasV2
  enum NativeInstanceOptimizationMode
    Direct
    EmptySchedule
    ForwardLocalFields
  end

  record NativeInstanceForwardedField,
    initialization : ProjectNativeInstanceIROperation,
    arithmetic : ProjectNativeInstanceIROperation

  # Key each substitution by the exact caller operation. The same leaf can
  # also be called on returned or aliased objects that must load their field.
  module NativeInstanceOptimizationSchedule
    def self.run(
      plan : ProjectNativeInstanceEmissionPlan,
      mode : NativeInstanceOptimizationMode,
      *,
      max_escape_operations : Int32 = 7,
      max_field_operations : Int32 = 7,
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
        arithmetic = leaf_arithmetic(leaf, field)
        next unless arithmetic && leaf_arithmetic(target, field).try(&.kind) == arithmetic.kind

        effects = assessment.field_effects
        next unless effects.field_initialization == ProjectNativeInstanceFieldWitness.new(allocation.source, field.declaration, initialization.source) &&
                    effects.field_read == ProjectNativeInstanceFieldWitness.new(allocation.source, field.declaration, target.operations.first.source)
        forwards[call] = NativeInstanceForwardedField.new(initialization, arithmetic)
      end
      forwards
    end

    private def self.leaf_arithmetic(ir : ProjectNativeInstanceMethodIR, field : ProjectNativeInstanceField) : ProjectNativeInstanceIROperation?
      operations = ir.operations
      return unless operations.size == 3 && ir.reference_tail.nil? && ir.allocation.nil?
      read, arithmetic, returned = operations
      return unless read.kind.field_read? && read.receiver_id == 0 && read.field.try(&.same?(field)) &&
                    (arithmetic.kind.checked_add_int32? || arithmetic.kind.wrapping_add_int32? ||
                    arithmetic.kind.wrapping_subtract_int32?) &&
                    arithmetic.left_id == read.result_id && arithmetic.right_id == 1 &&
                    returned.kind.return_value? && returned.left_id == arithmetic.result_id
      arithmetic
    end
  end
end
