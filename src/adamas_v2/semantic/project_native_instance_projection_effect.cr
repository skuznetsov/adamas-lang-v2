require "./project_native_instance_ir"

module AdamasV2
  # Resolve the getter's receiver and returned reference in the caller's ID space.
  module ProjectNativeInstanceProjectionEffect
    # Check each guard's targets only after charging its condition. A short
    # proof must stop before looking through the rest of the setter tree.
    # Only a complete visit can authorize the link update.
    def self.visit_setter(caller : ProjectNativeInstanceMethodIR, operation : ProjectNativeInstanceIROperation,
                          allocations, &) : ProjectNativeInstanceReferenceStore?
      call = operation.scalar_call
      return unless call && !call.projection
      store = call.target.local_reference_setter
      receiver = operation.receiver_id
      value = call.reference_id
      return unless store && receiver && value && allocations.has_key?(receiver) &&
                    storable?(caller, value, store, allocations)
      return unless store.field.value_type.kind.reference? && store.field.owner.same_type?(call.target.method.owner)
      tail = call.target.reference_tail
      return unless tail
      pending = [{nil, call.choice}] of Tuple(ProjectHirNodeHandle?, ProjectNativeInstanceIRReferenceChoice?)
      until pending.empty?
        source, choice = pending.pop
        yield source, nil if source
        if choice
          yield choice.condition, nil
          return unless storable?(caller, choice.then_id, store, allocations) && storable?(caller, choice.else_id, store, allocations)
          pending << {choice.else_call, choice.else_choice}
          pending << {choice.then_call, choice.then_choice}
        else
          yield store.source, store
          yield tail.base_source, nil
        end
      end
      store
    end

    # A setter in a scalar-returning caller may also store one of the
    # caller's formals.
    private def self.storable?(caller : ProjectNativeInstanceMethodIR, value : Int32, store : ProjectNativeInstanceReferenceStore, allocations) : Bool
      return true if allocations.has_key?(value)
      caller.method.result_type.kind.int32? && value > 0 &&
        caller.formals[value]?.try(&.value_type.same_type?(store.field.value_type)) == true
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

    # After a choice, one path has a target in every link state. A formal is
    # proved only when all states end at it. Fresh targets can differ, since
    # each has its own field state.
    def self.compatible_targets?(first : Int32?, target : Int32, allocations : Hash(Int32, ProjectNativeInstanceIROperation)) : Bool
      first.nil? || first == target || (allocations.has_key?(first) && allocations.has_key?(target))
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
