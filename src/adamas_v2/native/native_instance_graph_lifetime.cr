require "./project_native_instance_emission_plan"

module AdamasV2
  # Replay exact references in logical allocation slots, before SROA and
  # physical slot packing. Calls are indivisible with respect to retirement.
  class NativeInstanceGraphLifetime
    @last : Array(Int32)
    @fields = {} of Int32 => Hash(Int32, Int32)
    @results = {} of Int32 => Int32

    private def initialize(@plan : ProjectNativeInstanceEmissionPlan)
      @last = Array(Int32).new(@plan.root_slot_count, -1)
    end

    def self.releases(plan : ProjectNativeInstanceEmissionPlan) : Hash(Int32, Array(Int32))?
      return if plan.program.joined_thread || plan.program.foreign_retention
      new(plan).schedule
    end

    protected def schedule : Hash(Int32, Array(Int32))?
      instructions = @plan.program.instructions
      instructions.each_with_index do |instruction, index|
        case instruction
        when ProjectNativeInstanceConstructInstruction
          return unless construct(instruction, index)
        when ProjectNativeInstanceInvocation
          return unless invoke(instruction, index)
        when ProjectNativeInstanceAliasInstruction, ProjectNativeInstanceInt32LiteralInstruction,
             ProjectNativeInstanceCheckedAddInstruction, ProjectNativeInstancePutsInstruction
          # Alias operands already name the original root or SSA result.
        else
          return
        end
      end
      propagate(instructions.size)
    end

    private def construct(instruction : ProjectNativeInstanceConstructInstruction, index : Int32) : Bool
      slot = @plan.construction_root_slot(instruction.logical_object_id)
      @last[slot] = index
      arguments = instruction.initial_values
      arguments.each do |arg|
        @last[@plan.construction_root_slot(arg.slot)] = index if arg.is_a?(ProjectNativeInstanceRootRef)
      end
      instruction.initializer.field_writes.each do |write|
        next unless write.field.value_type.kind.reference?
        target = slot
        unless write.value_id == 0
          ref = arguments[write.value_id - 1].as?(ProjectNativeInstanceRootRef) || return false
          target = @plan.construction_root_slot(ref.slot)
        end
        (@fields[slot] ||= {} of Int32 => Int32)[write.field.index] = target
      end
      true
    end

    private def origin(reference : ProjectNativeInstanceReference) : Int32?
      case reference
      when ProjectNativeInstanceRootRef   then @plan.construction_root_slot(reference.slot)
      when ProjectNativeInstanceResultRef then @results[reference.value_id]?
      end
    end

    private def invoke(call : ProjectNativeInstanceInvocation, index : Int32) : Bool
      receiver = origin(call.receiver) || return false
      @last[receiver] = index
      ir = call.method_ir
      first = @plan.invocation_root_slot(call.result_id)
      argument = nil
      call.argument_count.times do |i|
        value = call.argument_at(i)
        next unless value.is_a?(ProjectNativeInstanceReference)
        slot = origin(value) || return false
        @last[slot] = index
        argument = slot if i == 0
        return false unless first || ir.reference_tail || ir.forwarded_reference_formal
      end

      if first
        ir.allocation_count.times { |offset| @last[first + offset] = index }
        # Scalar-returning methods only link fresh objects inside this call.
        return true unless ir.method.result_type.kind.reference?
        return factory(call, first)
      elsif tail = ir.reference_tail
        return false if tail.call
        if store = tail.store
          fields = @fields[receiver]? || return false
          old = fields[store.field.index]? || return false
          # The setter uses the owner at the very end of this edge's
          # lifetime. No earlier use can extend the old target past it.
          @last[old] = index
          fields[store.field.index] = argument || return false
        end
      elsif formal = ir.forwarded_reference_formal
        @results[call.result_id] = formal.value_id == 0 ? receiver : (argument || return false)
      elsif read = ir.reference_getter_read
        # Snapshot the identity now. Re-reading the field at a later SSA
        # use would follow a replacement instead of the saved reference.
        fields = @fields[receiver]? || return false
        target = fields[read.field.not_nil!.index]? || return false
        @results[call.result_id] = target
        @last[target] = index
      elsif ir.method.result_type.kind.reference?
        return false
      end
      true
    end

    # Map the method's sealed SSA namespace into this invocation's logical
    # range. All intermediate targets are protected until the call returns.
    private def factory(call : ProjectNativeInstanceInvocation, first : Int32) : Bool
      ir = call.method_ir
      return false if ir.return_choice
      result = @plan.invocation_result_root_slot(call.result_id) || return false
      values = {} of Int32 => Int32
      call.argument_count.times do |i|
        arg = call.argument_at(i)
        if arg.is_a?(ProjectNativeInstanceReference)
          values[i + 1] = origin(arg) || return false
        end
      end
      ordinal = 0
      ir.operations.each do |op|
        case op.kind
        when .allocate?
          values[op.result_id.not_nil!] = first + ordinal
          ordinal += 1
        when .initialize_field?
          field = op.field.not_nil!
          next unless field.value_type.kind.reference?
          owner = values[op.receiver_id.not_nil!]? || return false
          target = values[op.left_id.not_nil!]? || return false
          (@fields[owner] ||= {} of Int32 => Int32)[field.index] = target
        when .call_int32?
          nested = op.scalar_call.not_nil!
          return false if nested.choice
          next unless id = nested.reference_id
          store = nested.target.local_reference_setter || return false
          owner = values[op.receiver_id.not_nil!]? || return false
          target = values[id]? || return false
          fields = @fields[owner]? || return false
          fields[store.field.index] = target
        when .return_value?
          return false unless values[op.left_id.not_nil!]? == result
        else
          return false
        end
      end
      @results[call.result_id] = result
      true
    end

    # Only final edges remain. Both endpoints were live when each edge
    # was installed. Visit the latest seeds first, so each reachable slot
    # (including a cycle) has its maximum deadline on the first visit.
    private def propagate(size : Int32) : Hash(Int32, Array(Int32))?
      seeds = {} of Int32 => Array(Int32)
      @last.each_with_index do |index, slot|
        return if index < 0
        (seeds[index] ||= [] of Int32) << slot
      end
      (size - 1).downto(0) do |index|
        next unless pending = seeds[index]?
        until pending.empty?
          slot = pending.pop
          next if @last[slot] > index
          next unless fields = @fields[slot]?
          fields.each_value do |target|
            next if @last[target] >= index
            @last[target] = index
            pending << target
          end
        end
      end
      releases = {} of Int32 => Array(Int32)
      @last.each_with_index { |index, slot| (releases[index] ||= [] of Int32) << slot }
      releases
    end
  end
end
