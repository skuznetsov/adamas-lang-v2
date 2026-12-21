require "./project_native_instance_ir"

module AdamasV2
  # Resolve the getter's receiver and returned reference in the caller's ID space.
  module ProjectNativeInstanceProjectionEffect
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
