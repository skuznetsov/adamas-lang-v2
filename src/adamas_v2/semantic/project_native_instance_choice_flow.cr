require "./project_native_instance_program"

module AdamasV2
  record ProjectNativeInstanceChoiceOrigin,
    producer : ProjectNativeInstanceInvocation,
    targets : Hash(Int32, Int32 | ProjectNativeInstanceReference | ProjectNativeInstanceChoiceOrigin),
    cost : Int32

  # Optional, source ordered projection analysis. Identities are scoped to the
  # producing invocation, and allocation ordinals never denote SSA values.
  class ProjectNativeInstanceChoiceFlow
    private record Identity, invocation : Int32, ordinal : Int32

    # A nested choice belongs to one invocation. Keep reference identity for
    # shared subgraphs so equality never recursively hashes the entire DAG.
    class Value
      getter producer : ProjectNativeInstanceInvocation?
      getter alternatives : Hash(Int32, Identity | Value)
      getter cost : Int32

      def initialize(@producer, @alternatives, @cost)
      end
    end

    # Bound each walk independently of the source-order transfer budget.
    # Each descent consumes an edge, which also bounds the recursion depth.
    class ProjectionWalk
      @remaining = 64

      def visit? : Bool
        (@remaining -= 1) >= 0
      end
    end

    @fields = {} of Tuple(Identity, ProjectNativeInstanceField) => Value
    # A write through a selected receiver is exact for that same selection.
    # Any subsequent write drops this fact before it can be consumed.
    @selected_write : Tuple(Value, ProjectNativeInstanceField, Value)? = nil
    @values = {} of Int32 => Value
    @calls = {} of Int32 => ProjectNativeInstanceInvocation
    @external = {} of Identity => ProjectNativeInstanceReference
    @remaining : Int32
    @limit : Int32
    @failed = false

    def initialize(program : ProjectNativeInstanceProgram, max_transfers : Int32)
      raise ArgumentError.new("choice transfer budget must be nonnegative") if max_transfers < 0
      @limit = @remaining = max_transfers
      program.instructions.each do |instruction|
        break if @failed
        case instruction
        when ProjectNativeInstanceConstructInstruction
          id = Identity.new(-1, instruction.logical_object_id)
          @external[id] = ProjectNativeInstanceRootRef.new(instruction.logical_object_id)
          initialize_main(instruction, id)
        when ProjectNativeInstanceInvocation
          @calls[instruction.result_id] = instruction
          replay_call(instruction)
        when ProjectNativeInstanceForeignRetentionInstruction, ProjectNativeInstanceJoinedThreadInstruction
          clear_fields
        end
      end
    end

    def origin_of_result(call : ProjectNativeInstanceInvocation) : ProjectNativeInstanceChoiceOrigin?
      return unless @calls[call.result_id]?.try(&.same?(call))
      value = @values[call.result_id]?
      origin(value, ProjectionWalk.new, {} of UInt64 => ProjectNativeInstanceChoiceOrigin) if value
    end

    private def origin(value : Value, walk : ProjectionWalk,
                       memo : Hash(UInt64, ProjectNativeInstanceChoiceOrigin)) : ProjectNativeInstanceChoiceOrigin?
      return memo[value.object_id] if memo.has_key?(value.object_id)
      producer = value.producer
      return unless producer
      targets = {} of Int32 => Int32 | ProjectNativeInstanceReference | ProjectNativeInstanceChoiceOrigin
      value.alternatives.each do |ordinal, target|
        return unless walk.visit?
        resolved = case target
                   when Identity
                     target.invocation == producer.result_id ? target.ordinal : @external[target]?
                   when Value
                     origin(target, walk, memo)
                   end
        return unless resolved
        targets[ordinal] = resolved
      end
      memo[value.object_id] = ProjectNativeInstanceChoiceOrigin.new(producer, targets, value.cost)
    end

    private def charge : Bool
      if @remaining == 0
        @failed = true
        return false
      end
      @remaining -= 1
      true
    end

    private def singleton(id : Identity) : Value
      Value.new(nil, {0 => id} of Int32 => Identity | Value, 0)
    end

    private def resolve(ref) : Value?
      case ref
      when ProjectNativeInstanceRootRef
        id = Identity.new(-1, ref.slot)
        singleton(id) if @external.has_key?(id)
      when ProjectNativeInstanceResultRef
        @values[ref.value_id]?
      else
        nil
      end
    end

    private def initialize_main(instruction : ProjectNativeInstanceConstructInstruction, id : Identity) : Nil
      instruction.initializer.field_writes.each do |write|
        next unless write.field.value_type.kind.reference?
        return unless charge
        value = if write.value_id == 0
                  singleton(id)
                else
                  resolve(instruction.initial_values[write.value_id - 1])
                end
        @fields[{id, write.field}] = value if value
      end
    end

    private def replay_call(call : ProjectNativeInstanceInvocation) : Nil
      receiver = resolve(call.receiver)
      args = Array(Value?).new(call.argument_count) { |i| resolve(call.argument_at(i)) }
      ir = call.method_ir
      if store = ir.local_reference_setter
        return unless charge
        write(receiver, store.field, args.first?)
        return
      end
      if ir.reference_tail
        clear_fields
        return
      end
      if read = ir.reference_getter_read
        value = project(receiver, read.field.not_nil!)
        @values[call.result_id] = value if value
        return
      end
      if formal = ir.forwarded_reference_formal
        return unless charge
        value = formal.value_id == 0 ? receiver : args[formal.value_id - 1]?
        @values[call.result_id] = Value.new(value.producer, value.alternatives, @limit - @remaining) if value
        return
      end
      if ir.allocation
        value = factory(call, receiver, args)
        @values[call.result_id] = value if value
        return
      end
      # Scalar methods without reference writes cannot change reference links.
      if ir.operations.any? { |op| (op.kind.field_write? && op.field.try(&.value_type.kind.reference?)) || op.scalar_call }
        clear_fields
      end
    end

    private def write(receiver : Value?, field : ProjectNativeInstanceField, value : Value?) : Nil
      @selected_write = nil
      unless receiver
        @fields.reject! { |key, _| key[1].same?(field) }
        return
      end
      ids = reachable(receiver)
      unless ids
        clear_fields
        return
      end
      if ids.size == 1 && value
        @fields[{ids.first, field}] = value
      else
        ids.each { |id| @fields.delete({id, field}) }
        @selected_write = {receiver, field, value} if value
      end
    end

    # Visit each shared node once. Exhaustion invalidates all facts rather
    # than leaving a partial alias set.
    private def reachable(value : Value) : Set(Identity)?
      ids = Set(Identity).new
      seen = Set(UInt64).new
      pending = [value]
      walk = ProjectionWalk.new
      until pending.empty?
        node = pending.pop
        next unless seen.add?(node.object_id)
        node.alternatives.each_value do |target|
          return unless walk.visit?
          case target
          when Identity then ids.add(target)
          when Value    then pending << target
          end
        end
      end
      ids
    end

    private def clear_fields : Nil
      # Unknown writes may affect any alias.
      @fields.clear
      @selected_write = nil
    end

    private def project(receiver : Value?, field : ProjectNativeInstanceField) : Value?
      return unless receiver
      if selected = @selected_write
        holder, stored_field, value = selected
        if stored_field.same?(field) && holder.producer.try(&.result_id) == receiver.producer.try(&.result_id) &&
           holder.alternatives == receiver.alternatives
          if value.producer
            return unless charge
            return Value.new(value.producer, value.alternatives, @limit - @remaining)
          end
          # A definite store has one target regardless of the inner choices.
          targets = {} of Int32 => Identity | Value
          holder.alternatives.each_key do |key|
            return unless charge
            targets[key] = value.alternatives[0]
          end
          return Value.new(holder.producer, targets, @limit - @remaining)
        end
      end
      project_node(receiver, field, {} of Int32 => Int32, ProjectionWalk.new)
    end

    # Each path records only its own producer bindings. Reading a field
    # extends that path with a stored selection, never with unrelated arms.
    private def project_node(receiver : Value, field : ProjectNativeInstanceField,
                             bindings : Hash(Int32, Int32), walk : ProjectionWalk) : Value?
      result = {} of Int32 => Identity | Value
      receiver.alternatives.each do |key, target|
        return unless walk.visit? && charge
        if producer = receiver.producer
          bindings[producer.result_id] = key
        end
        projected = case target
                    when Identity
                      slot = @fields[{target, field}]?
                      return unless slot
                      restrict(slot, bindings, walk)
                    when Value
                      project_node(target, field, bindings, walk)
                    end
        return unless projected
        return Value.new(projected.producer, projected.alternatives, @limit - @remaining) unless producer
        bindings.delete(producer.result_id)
        result[key] = projected.producer ? projected : projected.alternatives[0]
      end
      Value.new(receiver.producer, result, @limit - @remaining)
    end

    # A repeated producer is already known along this path. Reduce it to
    # the matching arm. Leave independent subgraphs shared unless changed.
    private def restrict(value : Value, bindings : Hash(Int32, Int32), walk : ProjectionWalk) : Value?
      producer = value.producer
      return value unless producer && !bindings.empty?
      if key = bindings[producer.result_id]?
        return unless walk.visit?
        case target = value.alternatives[key]?
        when Identity then return singleton(target)
        when Value    then return restrict(target, bindings, walk)
        else               return
        end
      end
      changed = nil
      value.alternatives.each do |key, target|
        return unless walk.visit?
        next unless target.is_a?(Value)
        return unless charge
        child = restrict(target, bindings, walk)
        return unless child
        next if child.same?(target)
        changed ||= value.alternatives.dup
        changed[key] = child.producer ? child : child.alternatives[0]
      end
      changed ? Value.new(producer, changed, @limit - @remaining) : value
    end

    private def factory(call : ProjectNativeInstanceInvocation, receiver : Value?, args : Array(Value?)) : Value?
      ir = call.method_ir
      locals = {} of Int32 => Value
      locals[0] = receiver if receiver
      args.each_with_index { |arg, i| locals[i + 1] = arg if arg }
      ordinal = 0
      ids = {} of Int32 => Identity
      ir.operations.each do |op|
        if op.kind.allocate?
          return unless charge
          id = Identity.new(call.result_id, ordinal)
          ids[op.result_id.not_nil!] = id
          locals[op.result_id.not_nil!] = singleton(id)
          ordinal += 1
        elsif op.kind.initialize_field?
          field = op.field.not_nil!
          next unless field.value_type.kind.reference?
          return unless charge
          holder = ids[op.receiver_id.not_nil!]?
          value = op.left_id.try { |id| locals[id]? }
          # An unknown argument gives no fact for this fresh field. Continue
          # replay so later stores and calls still invalidate affected facts.
          @fields[{holder, field}] = value if holder && value
        elsif scalar = op.scalar_call
          if store = scalar.target.local_reference_setter
            return unless charge
            holder = op.receiver_id.try { |id| locals[id]? }
            value = scalar.reference_id.try { |id| locals[id]? }
            if choice = scalar.choice
              choices = [] of Int32
              choice.each_guard do |guard|
                return unless charge
                choices << guard.then_id unless guard.then_choice
                choices << guard.else_id unless guard.else_choice
              end
              value = nil unless choices.all? { |id| locals[id]? == value }
            end
            write(holder, store.field, value)
          elsif scalar.target.reference_tail || scalar.target.operations.any? { |child| (child.kind.field_write? && child.field.try(&.value_type.kind.reference?)) || child.scalar_call || child.kind.allocate? }
            clear_fields
          end
        elsif op.kind.call_factory?
          # Like an allocating scalar call. Its result has no known origin.
          clear_fields
        end
      end
      return unless ir.returned_local_allocation || ir.return_choice
      returned = ir.operations.last
      leaves = [] of Int32
      if choice = returned.return_choice
        choice.each_guard do |guard|
          return unless charge
          leaves << guard.then_id unless guard.then_choice
          leaves << guard.else_id unless guard.else_choice
        end
      elsif id = returned.left_id
        leaves << id
      end
      return if leaves.empty?
      alternatives = {} of Int32 => Identity | Value
      leaves.each do |leaf|
        return unless charge
        id = ids[leaf]?
        return unless id
        alternatives[id.ordinal] = id
      end
      if ir.returned_local_allocation && alternatives.size == 1
        id = alternatives.values.first.as(Identity)
        @external[id] = ProjectNativeInstanceResultRef.new(call.result_id)
        singleton(id)
      else
        Value.new(call, alternatives, @limit - @remaining)
      end
    end
  end
end
