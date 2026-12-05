require "./project_native_instance_program"

module AdamasV2
  enum ProjectNativeInstanceReferenceUnknown
    BudgetExhausted
    UnresolvedReference
  end

  record ProjectNativeInstanceReferenceTransfer,
    result_id : Int32,
    call_source : ProjectHirNodeHandle,
    return_source : ProjectHirNodeHandle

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

    def initialize(program : ProjectNativeInstanceProgram)
      @allocations = program.constructions.to_h { |allocation| {allocation.logical_object_id, allocation} }
      @invocations = program.invocations.to_h { |invocation| {invocation.result_id, invocation} }
      @edges = {} of Int32 => TransferEdge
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
      returned = operations.first?
      return unless operations.size == 1 && returned && returned.kind.return_value?

      reference = case returned.left_id
                  when 0
                    invocation.receiver
                  when 1
                    argument = invocation.argument
                    argument unless argument.is_a?(Int32)
                  end
      return unless reference
      @edges[result_id] = {reference, ProjectNativeInstanceReferenceTransfer.new(result_id, invocation.source, returned.source)}
    end
  end
end
