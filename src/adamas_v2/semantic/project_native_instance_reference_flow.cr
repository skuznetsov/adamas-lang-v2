require "./project_native_instance_program"
require "./project_native_instance_taint_analysis"
require "set"

module AdamasV2
  enum ProjectNativeInstanceReferenceUnknown
    BudgetExhausted
    UnresolvedReference
  end

  record ProjectNativeInstanceFieldRetention,
    holder : ProjectNativeInstanceConstructInstruction,
    retained : ProjectNativeInstanceConstructInstruction,
    write : ProjectNativeInstanceFieldWrite

  record ProjectNativeInstanceRetentionFact,
    state : ProjectNativeInstanceEffectState,
    witness : ProjectNativeInstanceFieldRetention?,
    unknown_reason : ProjectNativeInstanceReferenceUnknown?

  record ProjectNativeInstanceThreadPublication,
    allocation : ProjectNativeInstanceConstructInstruction,
    join_source : ProjectHirNodeHandle,
    call_source : ProjectHirNodeHandle

  record ProjectNativeInstancePublicationFact,
    state : ProjectNativeInstanceEffectState,
    witness : ProjectNativeInstanceThreadPublication?,
    unknown_reason : ProjectNativeInstanceReferenceUnknown?

  record ProjectNativeInstanceForeignEffects,
    ffi_exposed : ProjectNativeInstanceEffectState,
    foreign_retained : ProjectNativeInstanceEffectState,
    borrowed_at : ProjectHirNodeHandle?,
    retained_at : ProjectHirNodeHandle?,
    retrieved_at : ProjectHirNodeHandle?,
    released_at : ProjectHirNodeHandle?,
    unknown_reason : ProjectNativeInstanceReferenceUnknown?

  record ProjectNativeInstanceReferenceTransfer,
    result_id : Int32,
    call_source : ProjectHirNodeHandle,
    return_source : ProjectHirNodeHandle,
    field_retention : ProjectNativeInstanceFieldRetention? = nil

  record ProjectNativeInstanceReferenceOrigin,
    allocation : ProjectNativeInstanceConstructInstruction?,
    transfers : Array(ProjectNativeInstanceReferenceTransfer),
    unknown_reason : ProjectNativeInstanceReferenceUnknown?

  # A demand-scoped query over one sealed program. The cache stores transfer
  # edges, so a warm query accounts for the same edges as a cold query.
  class ProjectNativeInstanceReferenceFlow
    private alias TransferEdge = Tuple(ProjectNativeInstanceReference, ProjectNativeInstanceReferenceTransfer)

    @allocations : Hash(Int32, ProjectNativeInstanceConstructInstruction)
    @invocations : Hash(Int32, ProjectNativeInstanceInvocation)
    @edges : Hash(Int32, TransferEdge)
    @joined_thread : ProjectNativeInstanceJoinedThreadInstruction?
    @foreign_retention : ProjectNativeInstanceForeignRetentionInstruction?
    @potentially_mutated_reference_fields : Set(ProjectNominalNodeRef)

    def initialize(program : ProjectNativeInstanceProgram)
      @allocations = program.constructions.to_h { |allocation| {allocation.logical_object_id, allocation} }
      @invocations = program.invocations.to_h { |invocation| {invocation.result_id, invocation} }
      @edges = {} of Int32 => TransferEdge
      @joined_thread = program.joined_thread
      @foreign_retention = program.foreign_retention
      @potentially_mutated_reference_fields = Set(ProjectNominalNodeRef).new
      program.method_irs.each do |method_ir|
        store = method_ir.reference_tail.try(&.store)
        @potentially_mutated_reference_fields.add(store.field.declaration.source_ref) if store
      end
    end

    # ThreadShared evidence is scoped to this program's sealed handoff.
    def thread_publication(allocation : ProjectNativeInstanceConstructInstruction, max_operations : Int32) : ProjectNativeInstancePublicationFact
      raise ArgumentError.new("thread publication operation budget must be nonnegative") if max_operations < 0
      unless @allocations[allocation.logical_object_id]?.try(&.same?(allocation))
        return ProjectNativeInstancePublicationFact.new(:unknown, nil, :unresolved_reference)
      end
      if max_operations == 0
        return ProjectNativeInstancePublicationFact.new(:unknown, nil, :budget_exhausted)
      end
      thread = @joined_thread
      if thread && thread.invocation.receiver == ProjectNativeInstanceRootRef.new(allocation.logical_object_id)
        witness = ProjectNativeInstanceThreadPublication.new(allocation, thread.source, thread.invocation.source)
        return ProjectNativeInstancePublicationFact.new(:known_present, witness, nil)
      end
      ProjectNativeInstancePublicationFact.new(:known_absent, nil, nil)
    end

    # Report explicit source FFI edges, including a historical store/delete
    # interval. A foreign pointer is not a collector root or ownership grant.
    def foreign_effects(allocation : ProjectNativeInstanceConstructInstruction, max_operations : Int32) : ProjectNativeInstanceForeignEffects
      raise ArgumentError.new("foreign effect operation budget must be nonnegative") if max_operations < 0
      unless @allocations[allocation.logical_object_id]?.try(&.same?(allocation))
        return ProjectNativeInstanceForeignEffects.new(:unknown, :unknown, nil, nil, nil, nil, :unresolved_reference)
      end
      if max_operations == 0
        return ProjectNativeInstanceForeignEffects.new(:unknown, :unknown, nil, nil, nil, nil, :budget_exhausted)
      end

      region = @foreign_retention
      reference = ProjectNativeInstanceRootRef.new(allocation.logical_object_id)
      borrowed = region && region.borrowed == reference ? region.borrowed_at : nil
      if region && region.retained == reference
        return ProjectNativeInstanceForeignEffects.new(:known_present, :known_present, borrowed,
          region.retained_at, region.retrieved_at, region.released_at, nil)
      end
      exposed = borrowed ? ProjectNativeInstanceEffectState::KnownPresent : ProjectNativeInstanceEffectState::KnownAbsent
      ProjectNativeInstanceForeignEffects.new(exposed, :known_absent, borrowed, nil, nil, nil, nil)
    end

    def field_retention(allocation : ProjectNativeInstanceConstructInstruction, max_operations : Int32) : ProjectNativeInstanceRetentionFact
      raise ArgumentError.new("retention operation budget must be nonnegative") if max_operations < 0
      unless @allocations[allocation.logical_object_id]?.try(&.same?(allocation))
        return ProjectNativeInstanceRetentionFact.new(:unknown, nil, :unresolved_reference)
      end
      if max_operations == 0
        return ProjectNativeInstanceRetentionFact.new(:unknown, nil, :budget_exhausted)
      end
      writes = allocation.initializer.field_writes
      return ProjectNativeInstanceRetentionFact.new(:known_absent, nil, nil) if writes.all?(&.field.value_type.kind.int32?)
      # The supported reference profile has one field. Do not infer retention
      # from an arbitrary first field if a future profile adds mixed layouts.
      if writes.size == 1
        write = writes.first
        arguments = allocation.initial_values
        argument = arguments[write.value_id - 1]? if write.value_id > 0
        if write.field.value_type.kind.reference? && argument.is_a?(ProjectNativeInstanceRootRef) &&
           (retained = @allocations[argument.slot]?)
          witness = ProjectNativeInstanceFieldRetention.new(allocation, retained, write)
          return ProjectNativeInstanceRetentionFact.new(:known_present, witness, nil)
        end
      end
      ProjectNativeInstanceRetentionFact.new(:unknown, nil, :unresolved_reference)
    end

    def origin_of_receiver(invocation : ProjectNativeInstanceInvocation, max_transfers : Int32) : ProjectNativeInstanceReferenceOrigin
      raise ArgumentError.new("reference transfer budget must be nonnegative") if max_transfers < 0
      transfers = [] of ProjectNativeInstanceReferenceTransfer
      unless @invocations[invocation.result_id]?.same?(invocation)
        return ProjectNativeInstanceReferenceOrigin.new(nil, transfers, ProjectNativeInstanceReferenceUnknown::UnresolvedReference)
      end

      reference = invocation.receiver
      while reference.is_a?(ProjectNativeInstanceResultRef)
        if transfers.size == max_transfers
          return ProjectNativeInstanceReferenceOrigin.new(nil, transfers, ProjectNativeInstanceReferenceUnknown::BudgetExhausted)
        end
        edge = transfer_edge(reference.value_id)
        unless edge
          return ProjectNativeInstanceReferenceOrigin.new(nil, transfers, ProjectNativeInstanceReferenceUnknown::UnresolvedReference)
        end
        reference, transfer = edge
        transfers << transfer
      end

      allocation = @allocations[reference.as(ProjectNativeInstanceRootRef).slot]?
      reason = ProjectNativeInstanceReferenceUnknown::UnresolvedReference unless allocation
      ProjectNativeInstanceReferenceOrigin.new(allocation, transfers, reason)
    end

    private def transfer_edge(result_id : Int32) : TransferEdge?
      cached = @edges[result_id]?
      return cached if cached
      invocation = @invocations[result_id]?
      return unless invocation && invocation.method_ir.method.result_type.kind.reference?
      operations = invocation.method_ir.operations
      returned = operations.last
      if operations.size == 1 && returned.kind.return_value?
        reference = case returned.left_id
                    when 0
                      invocation.receiver
                    when 1
                      argument = invocation.argument
                      argument unless argument.is_a?(Int32)
                    end
        return unless reference
        transfer = ProjectNativeInstanceReferenceTransfer.new(result_id, invocation.source, returned.source)
        return @edges[result_id] = {reference, transfer}
      end
      read = operations.first
      receiver = invocation.receiver
      if operations.size == 2 && read.kind.field_read? && receiver.is_a?(ProjectNativeInstanceRootRef)
        holder = @allocations[receiver.slot]?
        return unless holder
        field = read.field
        return unless field
        # A sealed reachable tail body may overwrite the constructor's field.
        # In that case the old constructor operand is not a sound origin for a
        # later getter, even though the initialization witness remains valid.
        return if potentially_mutated_reference_field?(field)
        witness = field_retention(holder, max_operations: 1).witness
        return unless witness && witness.write.field.same?(field)
        transfer = ProjectNativeInstanceReferenceTransfer.new(result_id, invocation.source, returned.source, witness)
        @edges[result_id] = {ProjectNativeInstanceRootRef.new(witness.retained.logical_object_id), transfer}
      end
    end

    private def potentially_mutated_reference_field?(field : ProjectNativeInstanceField) : Bool
      @potentially_mutated_reference_fields.includes?(field.declaration.source_ref)
    end
  end
end
