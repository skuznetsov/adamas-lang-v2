require "../semantic/project_native_instance_ir"

module AdamasV2
  # The checks that an Int32 method does not need. The result of a `fitting`
  # operation is always an Int32. A `fitting` shift does not have the smallest
  # Int32 as its count. One machine instruction gives the result of a `single`
  # operation: neither operand of such a division is below zero and its divisor
  # is above zero, and the count of such a shift is from 0 to 31. An access in
  # `positions` always runs after the access it maps to, with an equal index
  # into an array of the same length.
  record NativeInstanceIntegerFacts,
    fitting : Set(ProjectNativeInstanceIROperation),
    single : Set(ProjectNativeInstanceIROperation),
    positions : Hash(ProjectNativeInstanceIROperation, ProjectNativeInstanceIROperation)

  # Finds the checked Int32 operations that cannot overflow and the array
  # indices that were checked before. LLVM drops most of these checks itself.
  # It does not carry what an access says about its index through an inner
  # loop, and it can compute the address of a repeated access twice.
  #
  # An access that did not trap leaves its index in -length...length, or in
  # 0...length where no index counts from the end. A comparison bounds both of
  # its sides in each arm. A label keeps the facts that all paths to it share.
  # The body is visited once, in source order. A loop starts with no facts
  # about the locals it assigns, so its first visit holds for every iteration.
  # An element read again before a write to its array has its old value. A call
  # can write any array of the receiver, and its result can be any Int32.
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
      # The last value read, by array field and index.
      getter elements : Hash(Tuple(Int32, Int32), Int32)
      # The first access, by array length and index.
      getter accesses : Hash(Tuple(Int32, Int32), ProjectNativeInstanceIROperation)
      # The state after a jump, where no code runs.
      getter? ended : Bool

      def initialize(
        @slots = {} of Int32 => Int32,
        @narrowed = {} of Int32 => Interval,
        @elements = {} of Tuple(Int32, Int32) => Int32,
        @accesses = {} of Tuple(Int32, Int32) => ProjectNativeInstanceIROperation,
        *,
        @ended = false,
      )
      end

      def copy : State
        State.new(@slots.dup, @narrowed.dup, @elements.dup, @accesses.dup)
      end

      def size : Int32
        @slots.size + @narrowed.size + @elements.size + @accesses.size
      end

      def forget_elements(field : Int32) : Nil
        @elements.reject! { |(array, _), _| array == field }
      end

      def forget_elements : Nil
        @elements.clear
      end
    end

    # Nil when a limit or an operation of another profile ends the analysis.
    def self.find(ir : ProjectNativeInstanceMethodIR, max_copied_facts : Int32 = MAX_COPIED_FACTS) : NativeInstanceIntegerFacts?
      new(ir.operations, ir.negative_index?, max_copied_facts).run if ir.int32_body?
    end

    private def initialize(@operations : Array(ProjectNativeInstanceIROperation), @negative_index : Bool, @max_copied_facts : Int32)
      @state = State.new
      @names = {} of Int32 => Int32
      @defined = {} of Int32 => Interval
      @joined = 0
      @copied = 0
      @branches = [] of State
      @jumps = {} of Int32 => State
    end

    protected def run : NativeInstanceIntegerFacts?
      safe = Set(ProjectNativeInstanceIROperation).new
      single = Set(ProjectNativeInstanceIROperation).new
      positions = {} of ProjectNativeInstanceIROperation => ProjectNativeInstanceIROperation
      loop_writes = written_by_loops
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
          field = operation.field.not_nil!
          length = field.value_type.array_length
          index = name(operation.left_id.not_nil!)
          first = @state.accesses[{length, index}] ||= operation
          positions[operation] = first unless first.same?(operation)
          narrow(@state, index, {@negative_index ? -length.to_i64 : 0_i64, length.to_i64 - 1})
          if operation.kind.array_write?
            @state.forget_elements(field.index)
          else
            result = operation.result_id.not_nil!
            @names[result] = (@state.elements[{field.index, index}] ||= result)
          end
        when .checked_add_int32?, .checked_subtract_int32?, .checked_multiply_int32?
          low, high = exact(operation)
          safe << operation if fits?(low, high)
          # Later operations run only if the result fits.
          @defined[operation.result_id.not_nil!] = {Math.max(low, INT32[0]), Math.min(high, INT32[1])}
        when .wrapping_add_int32?, .wrapping_subtract_int32?, .wrapping_multiply_int32?
          # A wrapped result can be any Int32.
          low, high = exact(operation)
          @defined[operation.result_id.not_nil!] = {low, high} if fits?(low, high)
        when .floor_divide_int32?, .floor_modulo_int32?
          left, right = operands(operation)
          if one_sign?(right) && (left[0] > INT32[0] || right[1] < -1 || right[0] > 0)
            safe << operation
            single << operation if left[0] >= 0 && right[0] > 0
          end
          low, high = operation.kind.floor_divide_int32? ? quotient(left, right) : modulus(left, right)
          @defined[operation.result_id.not_nil!] = {Math.max(low, INT32[0]), Math.min(high, INT32[1])}
          # Later operations run only if the divisor is not zero.
          narrow(@state, name(operation.right_id.not_nil!), {right[0] == 0 ? 1_i64 : INT32[0], right[1] == 0 ? -1_i64 : INT32[1]})
        when .bitwise_and_int32?, .bitwise_or_int32?, .bitwise_xor_int32?
          @defined[operation.result_id.not_nil!] = bitwise(operation.kind, *operands(operation))
        when .shift_left_int32?, .shift_right_int32?
          value, count = operands(operation)
          safe << operation if count[0] > INT32[0]
          single << operation if count[0] >= 0 && count[1] <= 31
          if shifted = shift(operation.kind, value, count)
            @defined[operation.result_id.not_nil!] = shifted
          end
        when .loop_start?
          slots, arrays, calls = loop_writes[loop_index]
          slots.each { |slot| @state.slots.delete(slot) }
          arrays.each { |field| @state.forget_elements(field) }
          @state.forget_elements if calls
          loop_index += 1
        when .field_if?, .loop_condition?
          return unless other = copy_state
          compare(operation, @state, other)
          @branches << other
        when .loop_forever?
          @branches << State.new(ended: true)
        when .condition_test?
          return unless jumped = copy_state
          compare(operation, @state, jumped)
          jump(operation, jumped)
        when .jump?
          jump(operation, @state)
          @state = State.new(ended: true)
        when .jump_label?
          @state = join(@jumps.delete(operation.label.not_nil!).not_nil!, @state)
        when .field_else?
          @state, @branches[-1] = @branches.last, @state
        when .field_end?
          @state = join(@branches.pop, @state)
        when .loop_end?
          @state = @branches.pop
        when .inner_call?
          # The object in a field can be the receiver, directly or through its
          # own fields.
          @state.forget_elements
        when .field_read?, .field_write?, .return_value?
          # No fact changes.
        else
          return
        end
      end
      NativeInstanceIntegerFacts.new(safe, single, positions)
    end

    # The local slots and the array fields that each loop writes, and whether it
    # makes a call.
    private def written_by_loops : Array(Tuple(Set(Int32), Set(Int32), Bool))
      written = [] of Tuple(Set(Int32), Set(Int32), Bool)
      open = [] of Int32
      @operations.each do |operation|
        case operation.kind
        when .loop_start?
          open << written.size
          written << {Set(Int32).new, Set(Int32).new, false}
        when .loop_end?
          open.pop
        when .local_write?
          open.each { |index| written[index][0] << operation.local_slot.not_nil! }
        when .array_write?
          open.each { |index| written[index][1] << operation.field.not_nil!.index }
        when .inner_call?
          open.each { |index| written[index] = {written[index][0], written[index][1], true} }
        end
      end
      written
    end

    private def name(value_id : Int32) : Int32
      @names[value_id]? || value_id
    end

    # The conditions of a branch that never runs can move a bound out of the
    # Int32 range, and arithmetic would move it further. Any bounds are right
    # there, so keep them in the range.
    private def interval(state : State, name : Int32) : Interval
      low, high = state.narrowed[name]? || @defined[name]? || INT32
      {Math.min(low, INT32[1]), Math.max(high, INT32[0])}
    end

    private def operands(operation : ProjectNativeInstanceIROperation) : Tuple(Interval, Interval)
      {interval(@state, name(operation.left_id.not_nil!)), interval(@state, name(operation.right_id.not_nil!))}
    end

    # The bounds of the result before any wrap. The operands have Int32
    # bounds, so none of these Int64 operations can overflow.
    private def exact(operation : ProjectNativeInstanceIROperation) : Interval
      left, right = operands(operation)
      case operation.kind
      when .checked_add_int32?, .wrapping_add_int32?
        {left[0] + right[0], left[1] + right[1]}
      when .checked_subtract_int32?, .wrapping_subtract_int32?
        {left[0] - right[1], left[1] - right[0]}
      else
        {left[0] * right[0], left[0] * right[1], left[1] * right[0], left[1] * right[1]}.minmax
      end
    end

    # In a branch that never runs, the bounds can be in reverse order.
    private def one_sign?(divisor : Interval) : Bool
      (divisor[0] > 0 && divisor[1] > 0) || (divisor[0] < 0 && divisor[1] < 0)
    end

    private def quotient(left : Interval, right : Interval) : Interval
      return {left[0] // right[0], left[0] // right[1], left[1] // right[0], left[1] // right[1]}.minmax if one_sign?(right)
      largest = Math.max(left[0].abs, left[1].abs)
      {-largest, largest}
    end

    # A modulus has the sign of the divisor and is closer to zero. It is also
    # not farther from zero than a dividend of the same sign.
    private def modulus(left : Interval, right : Interval) : Interval
      low = right[0] < 0 ? right[0] + 1 : 0_i64
      high = right[1] > 0 ? right[1] - 1 : 0_i64
      low = Math.max(low, left[0]) if left[1] <= 0
      high = Math.min(high, left[1]) if left[0] >= 0
      {low, high}
    end

    # The bounds of a shift whose count is not negative. A count above 31 gives
    # 0. A left shift that can lose bits has no bounds.
    private def shift(kind : ProjectNativeInstanceIROperationKind, value : Interval, count : Interval) : Interval?
      return if count[0] < 0
      counts = {Math.min(count[0], 31_i64), Math.min(count[1], 31_i64)}
      ends = if kind.shift_right_int32?
               {value[0] >> counts[0], value[0] >> counts[1], value[1] >> counts[0], value[1] >> counts[1]}
             else
               {value[0] << counts[0], value[0] << counts[1], value[1] << counts[0], value[1] << counts[1]}
             end
      low, high = ends.minmax
      low, high = Math.min(low, 0_i64), Math.max(high, 0_i64) if count[1] > 31
      {low, high} if fits?(low, high)
    end

    # A value from -2**n to 2**n - 1 has only copies of its sign above the n low
    # bits. If both operands have such bounds, the result has them too.
    private def bitwise(kind : ProjectNativeInstanceIROperationKind, left : Interval, right : Interval) : Interval
      largest = {left[1], right[1], ~left[0], ~right[0], 0_i64}.max
      mask = (1_i64 << (64 - largest.leading_zeros_count)) - 1
      positive = left[0] >= 0 && right[0] >= 0
      if kind.bitwise_and_int32?
        # A value that is not negative clears the sign and the bits above its own.
        limits = [left, right].select { |operand| operand[0] >= 0 }.map(&.last)
        limits.empty? ? {~mask, Math.max(left[1], right[1])} : {0_i64, limits.min}
      elsif kind.bitwise_or_int32?
        # Each bit that is added makes the value larger, except the sign bit.
        low = positive ? Math.max(left[0], right[0]) : Math.min(left[0], right[0])
        {low, left[1] < 0 || right[1] < 0 ? -1_i64 : mask}
      else
        {positive ? 0_i64 : ~mask, mask}
      end
    end

    private def fits?(low : Int64, high : Int64) : Bool
      low >= INT32[0] && high <= INT32[1]
    end

    private def narrow(state : State, name : Int32, limit : Interval) : Nil
      current = interval(state, name)
      narrowed = {Math.max(current[0], limit[0]), Math.min(current[1], limit[1])}
      state.narrowed[name] = narrowed unless narrowed == current
    end

    # `jumped` is the state after the comparison result that jumps.
    private def compare(operation : ProjectNativeInstanceIROperation, onward : State, jumped : State) : Nil
      met, other = operation.jump_if? ? {jumped, onward} : {onward, jumped}
      left = name(operation.left_id.not_nil!)
      right = name(operation.right_id.not_nil!)
      case operation.core_binding.not_nil!.operation
      when .int32_greater_than?     then order(left, right, met, other)
      when .int32_less_than?        then order(right, left, met, other)
      when .int32_less_or_equal?    then order(left, right, other, met)
      when .int32_greater_or_equal? then order(right, left, other, met)
      when .int32_equal?            then equate(left, right, met)
      when .int32_not_equal?        then equate(left, right, other)
      end
    end

    # In `greater` the value `left` is above `right`. In `other` it is not.
    private def order(left : Int32, right : Int32, greater : State, other : State) : Nil
      left_low, left_high = interval(@state, left)
      right_low, right_high = interval(@state, right)
      narrow(greater, left, {right_low + 1, INT32[1]})
      narrow(greater, right, {INT32[0], left_high - 1})
      narrow(other, left, {INT32[0], right_high})
      narrow(other, right, {left_low, INT32[1]})
    end

    private def equate(left : Int32, right : Int32, equal : State) : Nil
      limit = interval(@state, left)
      narrow(equal, left, interval(@state, right))
      narrow(equal, right, limit)
    end

    private def copy_state : State?
      @copied += @state.size
      @state.copy if @copied <= @max_copied_facts
    end

    private def jump(operation : ProjectNativeInstanceIROperation, state : State) : Nil
      label = operation.label.not_nil!
      earlier = @jumps[label]?
      @jumps[label] = earlier ? join(earlier, state) : state
    end

    private def join(one : State, two : State) : State
      return two if one.ended?
      return one if two.ended?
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
      one.elements.each { |key, value| result.elements[key] = value if two.elements[key]? == value }
      one.accesses.each { |key, access| result.accesses[key] = access if two.accesses[key]?.same?(access) }
      result
    end

    private def hull(one : Interval, two : Interval) : Interval
      {Math.min(one[0], two[0]), Math.max(one[1], two[1])}
    end
  end
end
