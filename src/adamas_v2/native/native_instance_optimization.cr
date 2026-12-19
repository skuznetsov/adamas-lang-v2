require "./project_native_instance_placement_analysis"

module AdamasV2
  enum NativeInstanceOptimizationMode
    Direct
    EmptySchedule
    ForwardLocalFields
  end

  alias NativeInstanceFieldSource = ProjectNativeInstanceIROperation | NativeInstanceFieldMerge

  # A merge belongs to one call, field and join. Its inputs are definitions,
  # not expressions to compute eagerly in the predecessor or the join.
  class NativeInstanceFieldMerge
    getter join : ProjectNativeInstanceIROperation
    getter field : ProjectNativeInstanceField
    getter then_source : NativeInstanceFieldSource
    getter else_source : NativeInstanceFieldSource

    protected def initialize(@join, @field, @then_source, @else_source)
    end
  end

  class NativeInstanceForwardedField
    getter leaf : ProjectNativeInstanceMethodIR
    @merges = {} of ProjectNativeInstanceIROperation => Array(NativeInstanceFieldMerge)

    protected def initialize(
      @leaf : ProjectNativeInstanceMethodIR,
      @sources : Hash(ProjectNativeInstanceIROperation, NativeInstanceFieldSource),
    )
      # Start at reads so an overwritten definition needs no phi. A nested
      # merge can be live solely as an input of another merge.
      pending = @sources.values
      while source = pending.pop?
        next unless source.is_a?(NativeInstanceFieldMerge)
        at_join = @merges[source.join] ||= [] of NativeInstanceFieldMerge
        next if at_join.includes?(source)
        at_join << source
        pending << source.then_source << source.else_source
      end
    end

    def source_for(read : ProjectNativeInstanceIROperation) : NativeInstanceFieldSource
      @sources[read]
    end

    def merges_at(join : ProjectNativeInstanceIROperation) : Array(NativeInstanceFieldMerge)
      @merges[join]?.try(&.dup) || [] of NativeInstanceFieldMerge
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

        # The method seal authenticates the constructor, formal and call
        # literal. Require adjacency independently so a future intervening
        # effect cannot silently extend this pass.
        operations = ir.operations
        next unless ir.allocation && ir.reference_tail.nil?
        fields = plan.class_for(ir.method.owner).klass.fields
        next unless operations.size == fields.size + 3
        allocation, call, returned = operations.first, operations[-2], operations.last
        next unless allocation.kind.allocate? && allocation.source == assessment.escape.allocation &&
                    call.kind.call_int32? && call.receiver_id == allocation.result_id &&
                    returned.kind.return_value? && returned.left_id == call.result_id

        target = call.scalar_call.try(&.target)
        next unless target
        # The nested target and the emitted body may be distinct IR objects
        # for the same declaration. Only substitute that exact scalar leaf.
        index = plan.program.method_index?(target.method)
        next unless index
        leaf = plan.program.method_ir_at(index)
        if forward = track_fields(allocation, operations[1, fields.size], target, leaf, assessment.field_effects.field_accesses)
          forwards[call] = forward
        end
      end
      forwards
    end

    private def self.track_fields(
      allocation : ProjectNativeInstanceIROperation,
      initializations : Array(ProjectNativeInstanceIROperation),
      target : ProjectNativeInstanceMethodIR,
      leaf : ProjectNativeInstanceMethodIR,
      accesses : Array(ProjectNativeInstanceFieldAccess),
    ) : NativeInstanceForwardedField?
      return if target.reference_tail || leaf.reference_tail || target.allocation || leaf.allocation
      return unless target.method.same?(leaf.method) && target.inventory.same?(leaf.inventory)
      operations = leaf.operations
      nested = target.operations
      return unless operations.size == nested.size

      # This table belongs to one allocation. Field identity, independent of
      # parameter order, selects the last definition for each read.
      current = FieldState.new
      initializations.each_with_index do |op, index|
        field = op.field
        return unless op.kind.initialize_field? && op.receiver_id == allocation.result_id &&
                      field && field.value_type.kind.int32? && !current.has_key?(field) &&
                      matches?(accesses[index]?, allocation, field, op)
        current[field] = op
      end

      # A read is an alias of the stored SSA value. Computing a scalar,
      # even a checked one, never changes the field until the write.
      sources = {} of ProjectNativeInstanceIROperation => NativeInstanceFieldSource
      branches = [] of Tuple(FieldState, FieldState?)
      cursor = initializations.size
      operations.each_with_index do |op, index|
        source_op = nested[index]
        return unless op.kind == source_op.kind && op.source.source_ref == source_op.source.source_ref
        case op.kind
        when .field_if?
          # Keep the entry untouched until the else arm starts. The two
          # paths share definitions, never the table being updated.
          branches << {current, nil}
          current = current.dup
        when .field_else?
          frame = branches.pop?
          return unless frame && frame[1].nil?
          branches << {frame[0], current}
          current = frame[0]
        when .field_end?
          then_exit = branches.pop?.try(&.[1])
          return unless then_exit
          then_exit.each do |field, then_source|
            else_source = current[field]
            next if then_source.same?(else_source)
            current[field] = NativeInstanceFieldMerge.new(op, field, then_source, else_source)
          end
        when .field_read?, .field_write?
          field = op.field
          return unless op.receiver_id == 0 && field && current.has_key?(field) &&
                        source_op.field.try(&.same?(field)) &&
                        matches?(accesses[cursor]?, allocation, field, source_op)
          cursor += 1
          if op.kind.field_write?
            current[field] = op
          else
            sources[op] = current[field]
          end
        when .checked_add_int32?, .wrapping_add_int32?, .wrapping_subtract_int32?
          # The emitter replays arithmetic, including unused checked results.
        when .return_value?
          return unless index == operations.size - 1
        else
          return
        end
      end
      return unless branches.empty? && cursor == accesses.size && !sources.empty?
      NativeInstanceForwardedField.new(leaf, sources)
    end

    private def self.matches?(access : ProjectNativeInstanceFieldAccess?, allocation, field, operation) : Bool
      return false unless access && access.kind == operation.kind
      access.witness == ProjectNativeInstanceFieldWitness.new(allocation.source, field.declaration, operation.source)
    end
  end
end
