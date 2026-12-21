require "./project_native_instance_ir"

module AdamasV2
  # Resolve the getter's receiver and returned reference in the caller's ID space.
  module ProjectNativeInstanceProjectionEffect
    # Only a direct, terminating tail can be summarized as one definite store.
    # Both operands must be fresh caller allocations. A projected receiver or
    # a formal can alias other storage and requires a different analysis.
    def self.relink(
      operation : ProjectNativeInstanceIROperation,
      allocations : Hash(Int32, ProjectNativeInstanceIROperation),
      bindings : ProjectNativeInstanceLocalLinks,
    ) : ProjectNativeInstanceReferenceStore?
      call = operation.scalar_call
      return unless call && !call.projection
      store = call.target.local_reference_setter
      receiver = operation.receiver_id
      value = call.reference_id
      return unless store && receiver && value && allocations.has_key?(receiver) && allocations.has_key?(value)
      return unless store.field.value_type.kind.reference? && store.field.owner.same_type?(call.target.method.owner)
      bindings[{receiver, store.field}] = value
      store
    end

    def self.record_initialization(bindings : ProjectNativeInstanceLocalLinks, operation : ProjectNativeInstanceIROperation) : Nil
      field = operation.field
      receiver = operation.receiver_id
      value = operation.left_id
      if field && field.value_type.kind.reference? && receiver && value
        bindings[{receiver, field}] = value
      end
      nil
    end

    def self.target_origin(
      caller : ProjectNativeInstanceMethodIR,
      operation : ProjectNativeInstanceIROperation,
      allocations : Hash(Int32, ProjectNativeInstanceIROperation),
      bindings : ProjectNativeInstanceLocalLinks,
      projection : ProjectNativeInstanceIRProjection,
    ) : ProjectHirNodeHandle?
      holder = operation.receiver_id
      return unless holder && allocations.has_key?(holder)
      field = projection.target.reference_getter_read.try(&.field)
      return unless field
      value = bindings[{holder, field}]?
      return unless value
      if allocation = allocations[value]?
        allocation.source
      else
        caller.formals[value]?.try(&.parameter).try(&.syntax)
      end
    end
  end
end
