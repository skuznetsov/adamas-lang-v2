require "./project_native_instance_emission_plan"

module AdamasV2
  # Plan one static table for the normal path of main. Only the layout
  # changes. Callees still publish their survivors at consecutive offsets.
  class NativeInstanceRootReuse
    # A segment tree of free runs supports first fit across adjacent retired
    # ranges without rescanning the whole live prefix at every allocation.
    private record Run, width : Int32, prefix : Int32, suffix : Int32, longest : Int32 do
      def join(right : Run) : Run
        Run.new(width + right.width,
          prefix == width ? width + right.prefix : prefix,
          right.suffix == right.width ? right.width + suffix : right.suffix,
          Math.max(Math.max(longest, right.longest), suffix + right.prefix))
      end
    end

    private FREE = Run.new(1, 1, 1, 1)
    private USED = Run.new(1, 0, 0, 0)
    @runs : Array(Run)
    @owners : Array(Int32?)
    @base = 1
    @capacity = 0

    private def initialize(@slots : Array(Int32?), count : Int32)
      @owners = Array(Int32?).new(count, nil)
      while @base < count
        @base *= 2
      end
      @runs = Array(Run).new(2 * @base, USED)
      count.times { |i| @runs[@base + i] = FREE }
      (@base - 1).downto(1) { |i| refresh(i) }
    end

    # The sealed program assigns logical ranges in instruction order.
    # Nil entries are virtual and never acquire or release a physical slot.
    def self.pack(plan : ProjectNativeInstanceEmissionPlan, slots : Array(Int32?), count : Int32,
                  releases : Hash(Int32, Array(Int32))) : Int32
      new(slots, count).layout(plan, releases)
    end

    protected def layout(plan, releases) : Int32
      cursor = 0
      plan.program.instructions.each_with_index do |instruction, index|
        size = case instruction
               when ProjectNativeInstanceConstructInstruction then 1
               when ProjectNativeInstanceInvocation           then instruction.method_ir.allocation_count
               else                                                0
               end
        if size > 0
          reserve(cursor, size)
          cursor += size
        end
        # The final use can itself allocate. Release only after reserving
        # the entire instruction, exactly as the emitter orders its clears.
        if retiring = releases[index]?
          retiring.each do |logical|
            next unless slot = @slots[logical]
            invalid! unless @owners[slot] == logical
            assign(slot, nil)
          end
        end
      end
      invalid! unless cursor == @slots.size && @owners.all?(&.nil?)
      @capacity
    end

    private def reserve(first : Int32, size : Int32) : Nil
      range = first...(first + size)
      width = range.count { |i| !@slots[i].nil? }
      return if width == 0
      slot = first_fit(width)
      range.each do |logical|
        next unless @slots[logical]
        invalid! if @owners[slot]
        @slots[logical] = slot
        assign(slot, logical)
        slot += 1
      end
      @capacity = Math.max(@capacity, slot)
    end

    private def first_fit(width : Int32) : Int32
      invalid! if @runs[1].longest < width
      node = 1
      start = 0
      while node < @base
        node *= 2
        left, right = @runs[node], @runs[node + 1]
        next if left.longest >= width
        return start + left.width - left.suffix if left.suffix + right.prefix >= width
        start += left.width
        node += 1
      end
      start
    end

    private def assign(slot : Int32, owner : Int32?) : Nil
      @owners[slot] = owner
      node = @base + slot
      @runs[node] = owner ? USED : FREE
      while node > 1
        node //= 2
        refresh(node)
      end
    end

    private def refresh(node : Int32) : Nil
      @runs[node] = @runs[2 * node].join(@runs[2 * node + 1])
    end

    private def invalid! : NoReturn
      raise ProjectNativeInstanceEmissionPlanError.new("InvalidRootSlots", "root layout violates generation ownership")
    end
  end
end
