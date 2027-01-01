module AdamasV2
  private class SchedulerProgram
    private class Frame
      # Loop tests and short-circuit operands add depth without entering
      # a statement list. They cannot consume an owner.
      property owner_statement_depth = -1
      property? owner_reachable = true
      property loop_owners : OwnerJoin?
    end

    # Each outgoing edge excludes the bindings it unwinds. The remaining
    # owners have their original slots and relative order, even if one of
    # the locals being dropped reused a released slot.
    private class OwnerJoin
      @entry : Array(OwnedRegion)
      @capacities : Hash(Int32, HeapCapacity)?
      @possible = 0_u64
      @definite = UInt64::MAX
      @vacant = UInt64::MAX
      @vacant_at = {} of Int32 => Int32
      @continues = false

      def initialize(@frame : Frame)
        @entry = @frame.owners.dup
        @capacities = @frame.heap.try(&.owners.dup)
      end

      def unchanged?(owners : Array(OwnedRegion)) : Bool
        owners == @entry
      end

      def edge(owners : Array(OwnedRegion)) : Nil
        @continues = true
        live = empty = 0_u64
        owners.each do |region|
          bit = 1_u64 << region.slot
          if depth = region.vacant_at
            # A whole move on either path requires a whole replacement.
            @vacant_at[region.slot] = Math.min(@vacant_at[region.slot]? || depth, depth)
            empty |= bit
            next
          end
          @possible |= bit
          live |= bit unless region.conditional
        end
        @definite &= live
        @vacant &= empty
      end

      def arm(&) : Nil
        edge(@frame.owners) if yield
        restore
      end

      def restore : Nil
        # Heap events describe emitted code and must survive restoration.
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
          empty = (@possible & (1_u64 << region.slot)) == 0
          @frame.heap.try(&.owners.delete(region.slot)) if empty
          empty && (@vacant & (1_u64 << region.slot)) == 0
        end
        # A conditional slot is reserved for guarded cleanup only.
        @frame.owners.map! do |region|
          bit = 1_u64 << region.slot
          vacant = (@vacant & bit) != 0
          if !vacant && (home = region.home)
            @frame.heap.try { |heap| heap.owners[region.slot] = HeapCapacity.new(home: home) }
          end
          region.copy_with(conditional: !vacant && (@definite & bit) == 0, vacant_at: vacant ? @vacant_at[region.slot] : nil)
        end
        true
      end
    end

    private def check_owner_backedge(node : SyntaxNode, owners : Array(OwnedRegion)) : Nil
      return unless @frame.owner_reachable?
      unless @frame.loop_owners.not_nil!.unchanged?(owners)
        reject(node, "this loop may repeat after moving or releasing an outer buffer")
      end
    end

    # A drained source may skip every handler. Each handler may run
    # first or follow any other handler that reaches the next wait.
    private def loop_body(node : SyntaxNode, &) : Nil
      check_owner_backedge(node, @frame.owners) if yield
      @frame.loop_owners.not_nil!.restore
    end
  end
end
