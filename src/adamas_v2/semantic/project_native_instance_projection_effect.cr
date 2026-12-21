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
      else_branch : Bool = false,
    ) : ProjectNativeInstanceReferenceStore?
      call = operation.scalar_call
      return unless call && !call.projection
      store = call.target.local_reference_setter
      receiver = operation.receiver_id
      value = (else_branch ? call.choice.try(&.else_id) : nil) || call.reference_id
      return unless store && receiver && value && allocations.has_key?(receiver) && allocations.has_key?(value)
      return unless store.field.value_type.kind.reference? && store.field.owner.same_type?(call.target.method.owner)
      bindings[{receiver, store.field}] = value
      store
    end

    # A conditional setter evaluates one guard and exactly one invocation.
    # Charge both source arms and each setter body, even for equal targets.
    def self.each_setter_source(
      call : ProjectNativeInstanceIRCall,
      store : ProjectNativeInstanceReferenceStore,
      tail : ProjectNativeInstanceReferenceTail,
      &
    ) : Nil
      if choice = call.choice
        yield choice.condition, nil
        yield choice.then_call, nil
        yield store.source, store
        yield tail.base_source, nil
        yield choice.else_call, nil
      end
      yield store.source, store
      yield tail.base_source, nil
    end

    # Only a projection can see different receivers after the choice.
    def self.each_path(call : ProjectNativeInstanceIRCall, bindings : ProjectNativeInstanceLocalLinks,
                       alternate : ProjectNativeInstanceLocalLinks?, &) : Nil
      yield bindings
      yield alternate if alternate && call.projection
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

    # Resolve one edge against the current caller state. A formal may be the
    # final receiver, but cannot be used as the holder of another getter.
    def self.step_origin(
      caller : ProjectNativeInstanceMethodIR,
      holder : Int32,
      allocations : Hash(Int32, ProjectNativeInstanceIROperation),
      bindings : ProjectNativeInstanceLocalLinks,
      projection : ProjectNativeInstanceIRProjection,
    ) : Tuple(Int32, ProjectHirNodeHandle)?
      return unless allocations.has_key?(holder)
      field = projection.target.reference_getter_read.try(&.field)
      return unless field
      value = bindings[{holder, field}]?
      return unless value
      if allocation = allocations[value]?
        {value, allocation.source}
      else
        formal = caller.formals[value]?
        return unless formal && formal.value_type.same_type?(field.value_type)
        source = formal.parameter.try(&.syntax)
        {value, source} if source
      end
    end
  end
end
