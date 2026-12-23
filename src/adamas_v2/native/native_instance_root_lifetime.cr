require "./project_native_instance_placement_analysis"
require "./native_instance_graph_lifetime"

module AdamasV2
  # Main is a straight-line stream of sealed operations. Compute lifetimes in
  # logical slots first, including virtual members of partially lowered graphs.
  # The layout maps these generation identities to physical slots later.
  class NativeInstanceRootLifetime
    @parents : Array(Int32)
    @last : Array(Int32)
    @results = {} of Int32 => Int32

    private def initialize(@plan : ProjectNativeInstanceEmissionPlan)
      count = @plan.root_slot_count
      @parents = Array(Int32).new(count, -1)
      @last = Array(Int32).new(count, -1)
    end

    def self.releases(plan : ProjectNativeInstanceEmissionPlan, *,
                      max_choice_visits : Int32 = NativeInstanceGraphLifetime::MAX_CHOICE_VISITS) : Hash(Int32, Array(Int32))?
      analyze(plan, max_choice_visits: max_choice_visits).try(&.releases)
    end

    def self.analyze(plan : ProjectNativeInstanceEmissionPlan, *,
                     projection : Array(Int32?)? = nil,
                     max_choice_visits : Int32 = NativeInstanceGraphLifetime::MAX_CHOICE_VISITS) : NativeInstanceRootSchedule?
      return unless plan.runtime_facts.clears_roots_after_last_use?
      return if ProjectNativeInstancePlacementAnalysis.implicit_observer(plan)
      if plan.runtime_facts.tracks_graph_lifetimes?
        # Never combine a partial replay with a conservative component.
        if graph = NativeInstanceGraphLifetime.analyze(plan, projection: projection, max_choice_visits: max_choice_visits)
          return graph
        end
      end
      new(plan).schedule.try { |releases| NativeInstanceRootSchedule.new(releases) }
    end

    protected def schedule : Hash(Int32, Array(Int32))?
      @plan.program.instructions.each_with_index do |instruction, index|
        case instruction
        when ProjectNativeInstanceConstructInstruction
          slot = @plan.construction_root_slot(instruction.logical_object_id)
          touch(slot, index)
          instruction.initial_values.each do |value|
            connect(slot, @plan.construction_root_slot(value.slot)) if value.is_a?(ProjectNativeInstanceRootRef)
          end
        when ProjectNativeInstanceInvocation
          return unless visit_call(instruction, index)
        when ProjectNativeInstanceJoinedThreadInstruction
          captured = origin(instruction.capture.receiver) || return
          touch(captured, index)
        when ProjectNativeInstanceForeignRetentionInstruction
          touch(@plan.construction_root_slot(instruction.borrowed.slot), index)
          touch(@plan.construction_root_slot(instruction.retained.slot), index)
        when ProjectNativeInstanceAliasInstruction, ProjectNativeInstanceInt32LiteralInstruction,
             ProjectNativeInstanceCheckedAddInstruction, ProjectNativeInstancePutsInstruction
          # Alias uses already name their original reference in the program.
        else
          return
        end
      end

      releases = {} of Int32 => Array(Int32)
      @parents.size.times do |slot|
        index = @last[root(slot)]
        return if index < 0
        (releases[index] ||= [] of Int32) << slot
      end
      releases
    end

    private def origin(reference : ProjectNativeInstanceReference) : Int32?
      case reference
      when ProjectNativeInstanceRootRef   then @plan.construction_root_slot(reference.slot)
      when ProjectNativeInstanceResultRef then @results[reference.value_id]?
      end
    end

    private def visit_call(call : ProjectNativeInstanceInvocation, index : Int32) : Bool
      receiver = origin(call.receiver) || return false
      touch(receiver, index)
      ir = call.method_ir
      first = @plan.invocation_root_slot(call.result_id)
      returns_reference = ir.method.result_type.kind.reference?
      if first
        # No caller-side release inside a method. Its local stores are sealed
        # to fresh objects. A returned graph may include any allocation and
        # any reference argument, including alternatives of a runtime choice.
        touch(first, index)
        (1...ir.allocation_count).each { |offset| connect(first, first + offset) }
      end

      argument = nil
      call.argument_count.times do |i|
        value = call.argument_at(i)
        next unless value.is_a?(ProjectNativeInstanceReference)
        slot = origin(value) || return false
        touch(slot, index)
        argument = slot if i == 0
        if first
          connect(first, slot) if returns_reference
        elsif ir.reference_tail
          # A tail can store the argument, including through recursion.
          connect(receiver, slot)
        elsif !ir.forwarded_reference_formal
          return false
        end
      end

      if returns_reference
        if first
          @results[call.result_id] = first
        elsif formal = ir.forwarded_reference_formal
          @results[call.result_id] = formal.value_id == 0 ? receiver : (argument || return false)
        elsif ir.reference_getter_read
          # Keep historical edges. A saved getter still denotes its old
          # target after a later overwrite of the field.
          @results[call.result_id] = receiver
        else
          return false
        end
      end
      true
    end

    private def touch(slot : Int32, index : Int32) : Nil
      @last[root(slot)] = index
    end

    # Negative sizes on representatives, with path halving. Shared and
    # cyclic graphs need no repeated walks at allocation boundaries.
    private def root(slot : Int32) : Int32
      while (parent = @parents[slot]) >= 0
        @parents[slot] = @parents[parent] if @parents[parent] >= 0
        slot = @parents[slot]
      end
      slot
    end

    private def connect(left : Int32, right : Int32) : Nil
      a, b = root(left), root(right)
      return if a == b
      a, b = b, a if @parents[a] > @parents[b]
      @parents[a] += @parents[b]
      @parents[b] = a
      @last[a] = Math.max(@last[a], @last[b])
    end
  end
end
