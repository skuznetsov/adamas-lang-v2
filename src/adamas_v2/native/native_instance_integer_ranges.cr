require "../semantic/project_native_instance_ir"

module AdamasV2
  # Finds the checked Int32 additions in a loop or array method that cannot
  # overflow. LLVM drops most of these checks itself, but it does not carry
  # what an array access says about its index through an inner loop.
  #
  # An access that did not trap leaves its index in -length...length, and a
  # comparison bounds both of its sides in each arm. The body is visited once,
  # in source order. A loop starts with no facts about the locals it assigns,
  # so its first visit holds for every iteration. Calls do not occur in these
  # bodies, and values read from memory have no facts.
  class NativeInstanceIntegerRanges
    # Each branch copies the facts of its method. Beyond this total no check
    # is removed, which bounds the work for a long method.
    MAX_COPIED_FACTS = 65_536

    private alias Interval = Tuple(Int64, Int64)
    private INT32 = {Int32::MIN.to_i64, Int32::MAX.to_i64}

    # A slot names the value it holds. Reads of an unchanged local share that
    # name, so a fact about one read holds for the others.
    private class State
      getter slots : Hash(Int32, Int32)
      getter narrowed : Hash(Int32, Interval)

      def initialize(@slots = {} of Int32 => Int32, @narrowed = {} of Int32 => Interval)
      end

      def copy : State
        State.new(@slots.dup, @narrowed.dup)
      end

      def size : Int32
        @slots.size + @narrowed.size
      end
    end

    def self.additions_without_overflow(ir : ProjectNativeInstanceMethodIR, max_copied_facts : Int32 = MAX_COPIED_FACTS) : Set(ProjectNativeInstanceIROperation)
      none = Set(ProjectNativeInstanceIROperation).new
      return none unless ir.loop_body? && ir.operations.any?(&.kind.checked_add_int32?)
      new(ir.operations, max_copied_facts).run || none
    end

    private def initialize(@operations : Array(ProjectNativeInstanceIROperation), @max_copied_facts : Int32)
      @state = State.new
      @names = {} of Int32 => Int32
      @defined = {} of Int32 => Interval
      @joined = 0
      @copied = 0
      @branches = [] of State
    end

    # Nil when a limit or an operation of another profile ends the analysis.
    protected def run : Set(ProjectNativeInstanceIROperation)?
      safe = Set(ProjectNativeInstanceIROperation).new
      loop_writes = slots_written_by_loops
      loop_index = 0
      @operations.each do |operation|
        case operation.kind
        when .constant_int32?
          literal = operation.literal.not_nil!.to_i64
          @defined[operation.result_id.not_nil!] = {literal, literal}
        when .local_read?
          result = operation.result_id.not_nil!
          @names[result] = (@state.slots[operation.local_slot.not_nil!] ||= result)
        when .local_write?
          @state.slots[operation.local_slot.not_nil!] = name(operation.left_id.not_nil!)
        when .array_read?, .array_write?
          length = operation.field.not_nil!.value_type.array_length.to_i64
          narrow(@state, name(operation.left_id.not_nil!), {-length, length - 1})
        when .checked_add_int32?
          low, high = sum(operation)
          safe << operation if fits?(low, high)
          # Later operations run only if the sum fits.
          @defined[operation.result_id.not_nil!] = {Math.max(low, INT32[0]), Math.min(high, INT32[1])}
        when .wrapping_add_int32?
          define_exact(operation, sum(operation))
        when .wrapping_subtract_int32?
          left, right = operands(operation)
          define_exact(operation, {left[0] - right[1], left[1] - right[0]})
        when .loop_start?
          loop_writes[loop_index].each { |slot| @state.slots.delete(slot) }
          loop_index += 1
        when .field_if?, .loop_condition?
          return unless other = copy_state
          compare(operation, @state, other)
          @branches << other
        when .field_else?
          @state, @branches[-1] = @branches.last, @state
        when .field_end?
          @state = join(@branches.pop, @state)
        when .loop_end?
          @state = @branches.pop
        when .field_read?, .field_write?, .return_value?
          # No fact changes.
        else
          return
        end
      end
      safe
    end

    private def slots_written_by_loops : Array(Set(Int32))
      written = [] of Set(Int32)
      open = [] of Int32
      @operations.each do |operation|
        case operation.kind
        when .loop_start?
          open << written.size
          written << Set(Int32).new
        when .loop_end?
          open.pop
        when .local_write?
          open.each { |index| written[index] << operation.local_slot.not_nil! }
        end
      end
      written
    end

    private def name(value_id : Int32) : Int32
      @names[value_id]? || value_id
    end

    private def interval(state : State, name : Int32) : Interval
      state.narrowed[name]? || @defined[name]? || INT32
    end

    private def operands(operation : ProjectNativeInstanceIROperation) : Tuple(Interval, Interval)
      {interval(@state, name(operation.left_id.not_nil!)), interval(@state, name(operation.right_id.not_nil!))}
    end

    private def sum(operation : ProjectNativeInstanceIROperation) : Interval
      left, right = operands(operation)
      {left[0] + right[0], left[1] + right[1]}
    end

    private def fits?(low : Int64, high : Int64) : Bool
      low >= INT32[0] && high <= INT32[1]
    end

    # A wrapped result can be any Int32.
    private def define_exact(operation : ProjectNativeInstanceIROperation, exact : Interval) : Nil
      @defined[operation.result_id.not_nil!] = exact if fits?(exact[0], exact[1])
    end

    private def narrow(state : State, name : Int32, limit : Interval) : Nil
      current = interval(state, name)
      narrowed = {Math.max(current[0], limit[0]), Math.min(current[1], limit[1])}
      state.narrowed[name] = narrowed unless narrowed == current
    end

    private def compare(operation : ProjectNativeInstanceIROperation, greater : State, other : State) : Nil
      left = name(operation.left_id.not_nil!)
      right = operation.right_id.try { |id| name(id) }
      left_low, left_high = interval(@state, left)
      right_low, right_high = right ? interval(@state, right) : {0_i64, 0_i64}
      narrow(greater, left, {right_low + 1, INT32[1]})
      narrow(other, left, {INT32[0], right_high})
      return unless right
      narrow(greater, right, {INT32[0], left_high - 1})
      narrow(other, right, {left_low, INT32[1]})
    end

    private def copy_state : State?
      @copied += @state.size
      @state.copy if @copied <= @max_copied_facts
    end

    private def join(one : State, two : State) : State
      result = State.new
      one.narrowed.each do |name, _|
        next unless two.narrowed.has_key?(name)
        result.narrowed[name] = hull(interval(one, name), interval(two, name))
      end
      one.slots.each do |slot, first|
        next unless second = two.slots[slot]?
        if first == second
          result.slots[slot] = first
          next
        end
        # The local holds one of two values. Later reads need a common name.
        @joined -= 1
        result.slots[slot] = @joined
        @defined[@joined] = hull(interval(one, first), interval(two, second))
      end
      result
    end

    private def hull(one : Interval, two : Interval) : Interval
      {Math.min(one[0], two[0]), Math.max(one[1], two[1])}
    end
  end
end
