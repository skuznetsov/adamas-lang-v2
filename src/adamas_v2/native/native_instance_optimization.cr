require "./project_native_instance_placement_analysis"

module AdamasV2
  enum NativeInstanceOptimizationMode
    Direct
    EmptySchedule
    ForwardLocalFields
  end

  alias NativeInstanceFieldSource = ProjectNativeInstanceIROperation | NativeInstanceFieldWrite | NativeInstanceFieldMerge
  alias NativeInstanceLiveMerges = Hash(Tuple(ProjectNativeInstanceIROperation, ProjectNativeInstanceIROperation), Array(NativeInstanceFieldMerge))

  # Two calls can share every operation of the same catalogued method.
  # Only the exact invocation identifies the value computed by a store.
  class NativeInstanceFieldWrite
    getter call : ProjectNativeInstanceIROperation
    getter write : ProjectNativeInstanceIROperation

    protected def initialize(@call, @write)
    end
  end

  # A merge belongs to one call, field and join. Its inputs are definitions,
  # not expressions to compute eagerly in the predecessor or the join.
  class NativeInstanceFieldMerge
    getter call : ProjectNativeInstanceIROperation
    getter join : ProjectNativeInstanceIROperation
    getter field : ProjectNativeInstanceField
    getter then_source : NativeInstanceFieldSource
    getter else_source : NativeInstanceFieldSource

    protected def initialize(@call, @join, @field, @then_source, @else_source)
    end
  end

  class NativeInstanceForwardedField
    getter leaf : ProjectNativeInstanceMethodIR

    protected def initialize(
      @call : ProjectNativeInstanceIROperation,
      @leaf : ProjectNativeInstanceMethodIR,
      @sources : Hash(ProjectNativeInstanceIROperation, NativeInstanceFieldSource),
      @merges : NativeInstanceLiveMerges,
    )
      # A later read can make an earlier call's merge live. Record it at
      # its producer, including nested merges needed only by another phi.
      pending = @sources.values
      while source = pending.pop?
        next unless source.is_a?(NativeInstanceFieldMerge)
        at_join = @merges[{source.call, source.join}] ||= [] of NativeInstanceFieldMerge
        next if at_join.includes?(source)
        at_join << source
        pending << source.then_source << source.else_source
      end
    end

    def source_for(read : ProjectNativeInstanceIROperation) : NativeInstanceFieldSource
      @sources[read]
    end

    def merges_at(join : ProjectNativeInstanceIROperation) : Array(NativeInstanceFieldMerge)
      @merges[{@call, join}]?.try(&.dup) || [] of NativeInstanceFieldMerge
    end
  end

  # Key each substitution by the exact caller operation. The same leaf can
  # also be called on returned or aliased objects that must load their field.
  module NativeInstanceOptimizationSchedule
    private alias FieldState = Hash(ProjectNativeInstanceField, NativeInstanceFieldSource)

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

        allocation = ir.allocation
        next unless allocation && allocation.source == assessment.escape.allocation && !ir.reference_tail
        fields = plan.class_for(ir.method.owner).klass.fields
        tracker = FieldTracker.new(allocation, assessment.field_effects.field_accesses)
        if chain = tracker.track(plan, ir.operations, fields.size)
          forwards.merge!(chain)
        end
      end
      forwards
    end

    # One tracker per fresh object. Publish only after the complete chain
    # has matched the sealed access trace, including discarded calls.
    private class FieldTracker
      @current = FieldState.new
      @cursor = 0
      @merges = NativeInstanceLiveMerges.new

      def initialize(@allocation : ProjectNativeInstanceIROperation, @accesses : Array(ProjectNativeInstanceFieldAccess))
      end

      def track(plan, operations, field_count) : Hash(ProjectNativeInstanceIROperation, NativeInstanceForwardedField)?
        return unless operations.size >= field_count + 3 && operations.first.same?(@allocation)
        operations[1, field_count].each do |op|
          field = op.field
          return unless op.kind.initialize_field? && op.receiver_id == @allocation.result_id &&
                        field && field.value_type.kind.int32? && !@current.has_key?(field) &&
                        matches?(field, op)
          @current[field] = op
          @cursor += 1
        end

        chain = {} of ProjectNativeInstanceIROperation => NativeInstanceForwardedField
        operations[(field_count + 1)...-1].each do |call|
          return unless call.kind.call_int32? && call.receiver_id == @allocation.result_id
          target = call.scalar_call.try(&.target)
          return unless target && (index = plan.program.method_index?(target.method))
          leaf = plan.program.method_ir_at(index)
          forward = track_call(call, target, leaf)
          return unless forward
          chain[call] = forward
        end
        returned = operations.last
        return unless @cursor == @accesses.size && returned.kind.return_value? &&
                      returned.left_id == operations[-2].result_id
        chain
      end

      private def track_call(call, target, leaf) : NativeInstanceForwardedField?
        return if target.reference_tail || leaf.reference_tail || target.allocation || leaf.allocation
        return unless target.method.same?(leaf.method) && target.inventory.same?(leaf.inventory)
        operations = leaf.operations
        nested = target.operations
        return unless operations.size == nested.size

        # A read is an alias of the stored SSA value. Computing a scalar,
        # even a checked one, never changes the field until the write.
        sources = {} of ProjectNativeInstanceIROperation => NativeInstanceFieldSource
        branches = [] of Tuple(FieldState, FieldState?)
        operations.each_with_index do |op, index|
          source_op = nested[index]
          return unless op.kind == source_op.kind && op.source.source_ref == source_op.source.source_ref
          case op.kind
          when .field_if?
            # Keep the entry untouched until the else arm starts. The two
            # paths share definitions, never the table being updated.
            branches << {@current, nil}
            @current = @current.dup
          when .field_else?
            frame = branches.pop?
            return unless frame && frame[1].nil?
            branches << {frame[0], @current}
            @current = frame[0]
          when .field_end?
            then_exit = branches.pop?.try(&.[1])
            return unless then_exit
            then_exit.each do |field, then_source|
              else_source = @current[field]
              next if then_source.same?(else_source)
              @current[field] = NativeInstanceFieldMerge.new(call, op, field, then_source, else_source)
            end
          when .field_read?, .field_write?
            field = op.field
            return unless op.receiver_id == 0 && field && @current.has_key?(field) &&
                          source_op.field.try(&.same?(field)) &&
                          matches?(field, source_op)
            @cursor += 1
            if op.kind.field_write?
              @current[field] = NativeInstanceFieldWrite.new(call, op)
            else
              sources[op] = @current[field]
            end
          when .checked_add_int32?, .wrapping_add_int32?, .wrapping_subtract_int32?
            # The emitter replays arithmetic, including unused checked results.
          when .return_value?
            return unless index == operations.size - 1
          else
            return
          end
        end
        return unless branches.empty? && !sources.empty?
        NativeInstanceForwardedField.new(call, leaf, sources, @merges)
      end

      private def matches?(field, operation) : Bool
        access = @accesses[@cursor]?
        return false unless access && access.kind == operation.kind
        access.witness == ProjectNativeInstanceFieldWitness.new(@allocation.source, field.declaration, operation.source)
      end
    end
  end
end
