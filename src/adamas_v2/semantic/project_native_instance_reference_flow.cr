require "./project_native_instance_program"
require "./project_native_instance_taint_analysis"
require "set"

module AdamasV2
  enum ProjectNativeInstanceReferenceUnknown
    BudgetExhausted
    UnresolvedReference
  end

  record ProjectNativeInstanceFieldRetention,
    holder : ProjectNativeInstanceReferenceAllocation,
    retained : ProjectNativeInstanceReferenceAllocation,
    write : ProjectNativeInstanceFieldWrite,
    argument_id : Int32 do
    def argument_source : ProjectHirNodeHandle
      object = holder
      unless write.value_id == 0
        if object.is_a?(ProjectNativeInstanceReturnedAllocation)
          return object.invocation.argument_source_at(argument_id - 1)
        end
        return object.argument_source(write.value_id - 1)
      end

      # A receiver write has no call argument. Its value comes from the
      # explicit self expression in the sealed initializer assignment.
      bridge = object.initializer.inventory.bridge
      assignment = bridge.source_origins.resolve(bridge.to_native(write.source))
      bridge.to_hir(assignment.origin.ref(assignment.node.children.last))
    end
  end

  record ProjectNativeInstanceRetentionFact,
    state : ProjectNativeInstanceEffectState,
    witness : ProjectNativeInstanceFieldRetention?,
    unknown_reason : ProjectNativeInstanceReferenceUnknown?

  record ProjectNativeInstanceThreadPublication,
    allocation : ProjectNativeInstanceReferenceAllocation,
    join_source : ProjectHirNodeHandle,
    call_source : ProjectHirNodeHandle,
    transfers : Array(ProjectNativeInstanceReferenceTransfer) = [] of ProjectNativeInstanceReferenceTransfer do
    def transfers : Array(ProjectNativeInstanceReferenceTransfer)
      @transfers.dup
    end
  end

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
    field_retention : ProjectNativeInstanceFieldRetention? = nil,
    field_store : ProjectNativeInstanceReferenceStore? = nil,
    argument_source : ProjectHirNodeHandle? = nil

  record ProjectNativeInstanceReferenceOrigin,
    allocation : ProjectNativeInstanceReferenceAllocation?,
    transfers : Array(ProjectNativeInstanceReferenceTransfer),
    unknown_reason : ProjectNativeInstanceReferenceUnknown?

  record ProjectNativeInstanceStrongEdge,
    holder : ProjectNativeInstanceReferenceAllocation,
    retained : ProjectNativeInstanceReferenceAllocation,
    source : ProjectHirNodeHandle,
    call_source : ProjectHirNodeHandle,
    argument_source : ProjectHirNodeHandle

  # Source-ordered facts over one sealed program. Queries charge the same
  # provenance edges on every access.
  class ProjectNativeInstanceReferenceFlow
    # A transfer can depend on both the receiver and the stored value. Links
    # share earlier evidence without copying complete paths at every call.
    private class Link
      getter edge : ProjectNativeInstanceReferenceTransfer
      getter receiver : Link?
      getter value : Link?

      def initialize(@edge : ProjectNativeInstanceReferenceTransfer, @receiver : Link?, @value : Link?)
      end
    end

    private record Value,
      allocation : ProjectNativeInstanceReferenceAllocation?,
      link : Link? = nil

    private record Slot,
      value : Value,
      constructor : ProjectNativeInstanceFieldRetention? = nil do
      def strong_edge(holder : ProjectNativeInstanceReferenceAllocation) : ProjectNativeInstanceStrongEdge?
        return unless child = value.allocation
        if initializer = constructor
          return ProjectNativeInstanceStrongEdge.new(holder, child, initializer.write.source, holder.call_source, initializer.argument_source)
        end
        return unless transfer = value.link.try(&.edge)
        return unless store = transfer.field_store
        return unless argument = transfer.argument_source
        ProjectNativeInstanceStrongEdge.new(holder, child, store.source, transfer.call_source, argument)
      end
    end

    private alias FieldSlots = Hash(Tuple(Int32, ProjectNominalNodeRef), Slot)

    @allocations : Hash(Int32, ProjectNativeInstanceReferenceAllocation)
    @invocations : Hash(Int32, ProjectNativeInstanceInvocation)
    @receivers : Hash(Int32, Value)
    @results : Hash(Int32, Value)
    @joined_thread : ProjectNativeInstanceJoinedThreadInstruction?
    @foreign_retention : ProjectNativeInstanceForeignRetentionInstruction?
    @foreign_fields : FieldSlots? = nil
    @thread_fields : FieldSlots? = nil
    @thread_capture : Value? = nil

    def initialize(program : ProjectNativeInstanceProgram)
      @allocations = program.reference_allocations.to_h { |allocation| {allocation.logical_object_id, allocation} }
      @invocations = program.invocations.to_h { |invocation| {invocation.result_id, invocation} }
      @receivers = {} of Int32 => Value
      @results = {} of Int32 => Value
      @joined_thread = program.joined_thread
      @foreign_retention = program.foreign_retention
      replay(program)
    end

    # Follow the value saved by main. Re-reading the getter at handoff could
    # follow a replacement that was never captured by the worker.
    def thread_capture_origin(max_transfers : Int32) : ProjectNativeInstanceReferenceOrigin
      trace_origin(@thread_capture || unknown_value, max_transfers)
    end

    # ThreadShared evidence is scoped to this program's sealed handoff.
    def thread_publication(allocation : ProjectNativeInstanceReferenceAllocation, max_operations : Int32) : ProjectNativeInstancePublicationFact
      raise ArgumentError.new("thread publication operation budget must be nonnegative") if max_operations < 0
      unless @allocations[allocation.logical_object_id]?.try(&.same?(allocation))
        return ProjectNativeInstancePublicationFact.new(:unknown, nil, :unresolved_reference)
      end
      if max_operations == 0
        return ProjectNativeInstancePublicationFact.new(:unknown, nil, :budget_exhausted)
      end
      if thread = @joined_thread
        origin = thread_capture_origin(max_transfers: max_operations - 1)
        unless root = origin.allocation
          return ProjectNativeInstancePublicationFact.new(:unknown, nil, origin.unknown_reason)
        end
        if root.same?(allocation)
          witness = ProjectNativeInstanceThreadPublication.new(allocation, thread.source, thread.capture.source, origin.transfers)
          return ProjectNativeInstancePublicationFact.new(:known_present, witness, nil)
        end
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

    # One fact per strong initializer write, in execution order.
    # The budget covers the allocation lookup, as in the singular query.
    def field_retentions(allocation : ProjectNativeInstanceReferenceAllocation, max_operations : Int32) : Array(ProjectNativeInstanceRetentionFact)
      raise ArgumentError.new("retention operation budget must be nonnegative") if max_operations < 0
      unless @allocations[allocation.logical_object_id]?.try(&.same?(allocation))
        return [ProjectNativeInstanceRetentionFact.new(:unknown, nil, :unresolved_reference)]
      end
      if max_operations == 0
        return [ProjectNativeInstanceRetentionFact.new(:unknown, nil, :budget_exhausted)]
      end
      facts = [] of ProjectNativeInstanceRetentionFact
      each_initial_reference(allocation) do |write, value, argument_id|
        if retained = value.allocation
          witness = ProjectNativeInstanceFieldRetention.new(allocation, retained, write, argument_id)
          facts << ProjectNativeInstanceRetentionFact.new(:known_present, witness, nil)
        else
          facts << ProjectNativeInstanceRetentionFact.new(:unknown, nil, :unresolved_reference)
        end
      end
      facts
    end

    # A singular answer cannot represent multiple strong fields, even when
    # their values alias. Callers needing the full layout use field_retentions.
    def field_retention(allocation : ProjectNativeInstanceReferenceAllocation, max_operations : Int32) : ProjectNativeInstanceRetentionFact
      facts = field_retentions(allocation, max_operations)
      return ProjectNativeInstanceRetentionFact.new(:known_absent, nil, nil) if facts.empty?
      return facts.first if facts.size == 1
      ProjectNativeInstanceRetentionFact.new(:unknown, nil, :unresolved_reference)
    end

    def foreign_strong_edges(holder : ProjectNativeInstanceReferenceAllocation) : Tuple(Array(ProjectNativeInstanceStrongEdge), Bool)
      strong_edges(holder, @foreign_fields)
    end

    def thread_strong_edges(holder : ProjectNativeInstanceReferenceAllocation) : Tuple(Array(ProjectNativeInstanceStrongEdge), Bool)
      strong_edges(holder, @thread_fields)
    end

    # Missing slots in a boundary snapshot are unknown. Preserve exact
    # siblings even when another field could not be resolved.
    private def strong_edges(holder : ProjectNativeInstanceReferenceAllocation, fields : FieldSlots?) : Tuple(Array(ProjectNativeInstanceStrongEdge), Bool)
      edges = [] of ProjectNativeInstanceStrongEdge
      return {edges, true} unless fields && @allocations[holder.logical_object_id]?.try(&.same?(holder))
      unresolved = false
      holder.klass.fields.each do |field|
        next unless field.value_type.kind.reference?
        slot = fields[{holder.logical_object_id, field.declaration.source_ref}]?
        if edge = slot.try(&.strong_edge(holder))
          edges << edge
        else
          unresolved = true
        end
      end
      {edges, unresolved}
    end

    # Results and receivers are captured at the source call, before subsequent
    # stores. A query cannot borrow a later field value for an earlier read.
    def origin_of_receiver(invocation : ProjectNativeInstanceInvocation, max_transfers : Int32) : ProjectNativeInstanceReferenceOrigin
      query_origin(invocation, max_transfers, @receivers)
    end

    def origin_of_result(invocation : ProjectNativeInstanceInvocation, max_transfers : Int32) : ProjectNativeInstanceReferenceOrigin
      query_origin(invocation, max_transfers, @results)
    end

    private def unknown_value : Value
      Value.new(nil)
    end

    private def query_origin(invocation : ProjectNativeInstanceInvocation, budget : Int32,
                             facts : Hash(Int32, Value)) : ProjectNativeInstanceReferenceOrigin
      value = if @invocations[invocation.result_id]?.try(&.same?(invocation))
                facts[invocation.result_id]? || unknown_value
              else
                unknown_value
              end
      trace_origin(value, budget)
    end

    private def trace_origin(value : Value, budget : Int32) : ProjectNativeInstanceReferenceOrigin
      raise ArgumentError.new("reference transfer budget must be nonnegative") if budget < 0
      transfers = [] of ProjectNativeInstanceReferenceTransfer
      seen = Set(Int32).new
      pending = [] of Link
      pending << value.link.not_nil! if value.link
      until pending.empty?
        # A receiver and a stored value can share the same earlier getter.
        link = pending.pop
        next unless seen.add?(link.edge.result_id)
        if transfers.size == budget
          return ProjectNativeInstanceReferenceOrigin.new(nil, transfers, :budget_exhausted)
        end
        transfers << link.edge
        pending << link.value.not_nil! if link.value
        pending << link.receiver.not_nil! if link.receiver
      end
      reason = ProjectNativeInstanceReferenceUnknown::UnresolvedReference unless value.allocation
      ProjectNativeInstanceReferenceOrigin.new(value.allocation, transfers, reason)
    end

    private def transferred(value : Value, edge : ProjectNativeInstanceReferenceTransfer, receiver : Value? = nil) : Value
      return unknown_value unless value.allocation
      Value.new(value.allocation, Link.new(edge, receiver.try(&.link), value.link))
    end

    private def resolve(reference : ProjectNativeInstanceReference) : Value
      case reference
      when ProjectNativeInstanceRootRef
        Value.new(@allocations[reference.slot]?.as?(ProjectNativeInstanceConstructInstruction))
      when ProjectNativeInstanceResultRef
        @results[reference.value_id]? || unknown_value
      else
        unknown_value
      end
    end

    private def replay(program : ProjectNativeInstanceProgram) : Nil
      fields = FieldSlots.new
      returned = program.returned_allocations.to_h { |object| {object.invocation, object} }
      methods = program.method_irs.to_h { |ir| {ir.method, ir} }
      program.instructions.each do |instruction|
        case instruction
        when ProjectNativeInstanceConstructInstruction
          initialize_fields(instruction, fields)
        when ProjectNativeInstanceInvocation
          receiver = resolve(instruction.receiver)
          @receivers[instruction.result_id] = receiver
          argument = instruction.argument
          argument_value = argument.is_a?(ProjectNativeInstanceReference) ? resolve(argument) : unknown_value
          ir = instruction.method_ir
          if ir.reference_tail
            apply_tail(instruction, receiver, argument_value, fields, methods)
            next
          end
          if object = returned[instruction]?
            # A body containing only constructors cannot mutate the selected
            # object's links after initialization.
            # A missing slot leaves getter forwarding and publication unknown.
            edge = ProjectNativeInstanceReferenceTransfer.new(instruction.result_id, instruction.source,
              ir.operations.last.source, argument_source: instruction.argument_count == 1 ? instruction.argument_source : nil)
            @results[instruction.result_id] = transferred(Value.new(object), edge)
            initialize_fields(object, fields) if ir.operations.all? { |op| op.kind.allocate? || op.kind.initialize_field? || op.kind.return_value? }
            next
          end
          operations = ir.operations
          if ir.method.result_type.kind.reference?
            @results[instruction.result_id] = reference_result(instruction, receiver, argument_value, fields)
          end
          # Calls and allocations may enter code outside this field corridor.
          if operations.any? { |op| op.scalar_call || op.kind.allocate? || (op.kind.field_write? && !op.field.try(&.value_type.kind.int32?)) }
            fields.clear
          end
        when ProjectNativeInstanceForeignRetentionInstruction
          @foreign_fields = fields
          fields = FieldSlots.new
        when ProjectNativeInstanceJoinedThreadInstruction
          @thread_capture = resolve(instruction.capture.receiver)
          @thread_fields = fields
          fields = FieldSlots.new
        end
      end
    end

    # Factory writes use the lowered operand, which can permute or repeat
    # source arguments. Preserve the history of each actual value.
    private def each_initial_reference(allocation : ProjectNativeInstanceReferenceAllocation, &) : Nil
      arguments = allocation.initial_values if allocation.is_a?(ProjectNativeInstanceConstructInstruction)
      if allocation.is_a?(ProjectNativeInstanceReturnedAllocation)
        operations = allocation.invocation.method_ir.operations.select { |op| op.kind.initialize_field? && op.receiver_id == allocation.operation.result_id }
      end
      allocation.initializer.field_writes.each_with_index do |write, index|
        next unless write.field.value_type.kind.reference?
        if write.value_id == 0
          yield write, Value.new(allocation), 0
        else
          if allocation.is_a?(ProjectNativeInstanceReturnedAllocation)
            operand = operations.not_nil![index].left_id.not_nil!
            # Another object of the same body has no identity here, so the
            # slot stays unknown.
            argument = allocation.invocation.argument_at(operand - 1) if operand <= allocation.invocation.argument_count
          else
            operand = write.value_id
            argument = arguments.not_nil![operand - 1]
          end
          yield write, argument.is_a?(ProjectNativeInstanceReference) ? resolve(argument) : unknown_value, operand
        end
      end
    end

    private def initialize_fields(allocation : ProjectNativeInstanceReferenceAllocation, fields : FieldSlots) : Nil
      each_initial_reference(allocation) do |write, value, argument_id|
        next unless retained = value.allocation
        witness = ProjectNativeInstanceFieldRetention.new(allocation, retained, write, argument_id)
        fields[{allocation.logical_object_id, write.field.declaration.source_ref}] = Slot.new(value, witness)
      end
    end

    private def invalidate_field(fields : FieldSlots,
                                 receiver : Value, field : ProjectNominalNodeRef) : Nil
      if holder = receiver.allocation
        fields.delete({holder.logical_object_id, field})
      else
        fields.reject! { |key, _| key[1] == field }
      end
    end

    private def apply_tail(instruction : ProjectNativeInstanceInvocation, receiver : Value,
                           argument : Value,
                           fields : FieldSlots,
                           methods : Hash(ProjectNativeInstanceMethod, ProjectNativeInstanceMethodIR)) : Nil
      ir = instruction.method_ir
      tail = ir.reference_tail.not_nil!
      if !tail.call && (store = tail.store)
        field = store.field.declaration.source_ref
        if holder = receiver.allocation
          key = {holder.logical_object_id, field}
          edge = ProjectNativeInstanceReferenceTransfer.new(instruction.result_id, instruction.source,
            tail.base_source, field_store: store, argument_source: instruction.argument_source)
          value = transferred(argument, edge, receiver)
          if value.allocation
            fields[key] = Slot.new(value)
          else
            fields.delete(key)
          end
        else
          invalidate_field(fields, receiver, field)
        end
      elsif tail.call
        # The sealed graph is finite. A repeated method cannot introduce a
        # new field, and every reachable store is a possible write.
        current = ir
        visited = Set(ProjectNativeInstanceMethod).new
        while visited.add?(current.method)
          if store = current.reference_tail.try(&.store)
            invalidate_field(fields, receiver, store.field.declaration.source_ref)
          end
          call = current.reference_tail.try(&.call)
          break unless call
          target = methods[call.target]?
          unless target && target.reference_tail
            fields.clear
            break
          end
          current = target
        end
      end
    end

    private def reference_result(instruction : ProjectNativeInstanceInvocation, receiver : Value,
                                 argument : Value,
                                 fields : FieldSlots) : Value
      operations = instruction.method_ir.operations
      returned = operations.last?
      return unknown_value unless returned && returned.kind.return_value?
      if formal = instruction.method_ir.forwarded_reference_formal
        argument_source = instruction.argument_source_at(formal.value_id - 1) if formal.parameter
        edge = ProjectNativeInstanceReferenceTransfer.new(instruction.result_id, instruction.source,
          returned.source, argument_source: argument_source)
        return transferred(formal.parameter ? argument : receiver, edge)
      end
      if operations.size == 2
        read = operations.first
        if read.kind.field_read? && read.receiver_id == 0 && returned.left_id == read.result_id &&
           (field = read.field) && field.value_type.kind.reference? && (holder = receiver.allocation)
          slot = fields[{holder.logical_object_id, field.declaration.source_ref}]?
          if slot
            edge = ProjectNativeInstanceReferenceTransfer.new(instruction.result_id, instruction.source,
              returned.source, slot.constructor)
            return transferred(slot.value, edge, receiver)
          end
        end
      end
      unknown_value
    end
  end
end
