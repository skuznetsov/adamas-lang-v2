require "./project_native_instance_ir"

module AdamasV2
  # Resolve the getter's receiver and returned reference in the caller's ID space.
  module ProjectNativeInstanceProjectionEffect
    # Validate every possible setter operand before updating the frontier.
    def self.setter_store(operation : ProjectNativeInstanceIROperation,
                          allocations) : ProjectNativeInstanceReferenceStore?
      call = operation.scalar_call
      return unless call && !call.projection
      store = call.target.local_reference_setter
      receiver = operation.receiver_id
      value = call.reference_id
      return unless store && receiver && value && allocations.has_key?(receiver) && allocations.has_key?(value)
      return unless store.field.value_type.kind.reference? && store.field.owner.same_type?(call.target.method.owner)
      if choice = call.choice
        valid = true
        choice.each_guard do |guard|
          valid = false unless allocations.has_key?(guard.then_id) && allocations.has_key?(guard.else_id)
        end
        return unless valid
      end
      store
    end

    # Charge each source occurrence once in source order, including nested
    # guards and the body of every possible setter invocation.
    def self.each_setter_source(call : ProjectNativeInstanceIRCall,
                                store : ProjectNativeInstanceReferenceStore,
                                tail : ProjectNativeInstanceReferenceTail, &) : Nil
      pending = [{nil, call.choice}] of Tuple(ProjectHirNodeHandle?, ProjectNativeInstanceIRReferenceChoice?)
      until pending.empty?
        source, choice = pending.pop
        yield source, nil if source
        if choice
          yield choice.condition, nil
          pending << {choice.else_call, choice.else_choice}
          pending << {choice.then_call, choice.then_choice}
        else
          yield store.source, store
          yield tail.base_source, nil
        end
      end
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
