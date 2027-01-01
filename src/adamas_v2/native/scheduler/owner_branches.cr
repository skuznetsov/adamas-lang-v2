module AdamasV2
  private class SchedulerProgram
    private class Frame
      # Only the body of an admitted arm can consume an outer binding.
      # Short-circuit operands and loop tests introduce their own depth.
      property owner_arm_depth = -1
    end

    # Arm locals have dropped by the time we collect the outgoing edge.
    # Surviving entries therefore have their original slot and relative
    # order, even if an arm temporarily reused a released slot.
    private class OwnerJoin
      @entry : Array(OwnedRegion)
      @capacities : Hash(Int32, HeapCapacity)?
      @possible = 0_u64
      @definite = UInt64::MAX
      @continues = false

      def initialize(@frame : Frame)
        @entry = @frame.owners.dup
        @capacities = @frame.heap.try(&.owners.dup)
      end

      def arm(depth : Int32, &) : Nil
        previous = @frame.owner_arm_depth
        @frame.owner_arm_depth = depth
        continues = yield
        @frame.owner_arm_depth = previous
        if continues
          @continues = true
          live = 0_u64
          @frame.owners.each do |region|
            bit = 1_u64 << region.slot
            @possible |= bit
            live |= bit unless region.conditional
          end
          @definite &= live
        end
        # Restore the split, including after the final arm. Heap events
        # describe emitted code and must survive restoration.
        @frame.owners.replace(@entry)
        if capacities = @capacities
          owners = @frame.heap.not_nil!.owners
          owners.clear
          owners.merge!(capacities)
        end
      end

      def merge : Bool
        return false unless @continues
        @frame.owners.reject! do |region|
          gone = (@possible & (1_u64 << region.slot)) == 0
          @frame.heap.try(&.owners.delete(region.slot)) if gone
          gone
        end
        # A conditional slot is reserved for guarded cleanup only.
        @frame.owners.map! do |region|
          region.copy_with(conditional: (@definite & (1_u64 << region.slot)) == 0)
        end
        true
      end
    end
  end
end
