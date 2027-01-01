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
      @present = UInt64::MAX
      @possible = 0_u64
      @definite = UInt64::MAX
      @vacant = UInt64::MAX
      @vacant_at = {} of Int32 => Int32
      @continues = false

      private record Projection, slots : UInt64 = 0_u64, minimum : Int32 = Int32::MAX
      @projections = {} of Tuple(String, Int32, Int32) => Projection

      def initialize(@frame : Frame)
        @entry = @frame.owners.dup
        @capacities = @frame.heap.try(&.owners.dup)
        @entry.each do |region|
          next unless (name = region.name) && (home = region.home)
          home.projections.each do |offset, depth|
            key = {name, offset, depth}
            previous = @projections[key]? || Projection.new
            @projections[key] = Projection.new(previous.slots | (1_u64 << region.slot))
          end
        end
      end

      def unchanged?(owners : Array(OwnedRegion)) : Bool
        owners == @entry
      end

      def edge(owners : Array(OwnedRegion)) : Nil
        @continues = true
        live = empty = present = 0_u64
        owners.each do |region|
          bit = 1_u64 << region.slot
          present |= bit
          if depth = region.vacant_at
            # Preserve ancestor loss even when another edge is live.
            @vacant_at[region.slot] = Math.min(@vacant_at[region.slot]? || depth, depth)
          end
          if region.vacant
            empty |= bit
            next
          end
          @possible |= bit
          live |= bit unless region.conditional
        end
        @present &= present
        @definite &= live
        @vacant &= empty
        @projections.each do |key, projection|
          # An inherited set counts once and only inside an enclosing place.
          slots = projection.slots
          missing = (empty & slots).popcount.to_i
          missing += 1 if owners.any? { |region| region.proves_gap_in?(slots) }
          @projections[key] = projection.copy_with(minimum: missing) if missing < projection.minimum
        end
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
        # A common hole may be refilled separately. Only a vacancy
        # beyond all common holes survives such a write in this projection.
        gaps = @projections.values.compact_map do |projection|
          slots = projection.slots
          next unless (@present & slots) == slots
          slots & @possible & ~@definite if projection.minimum > (@vacant & slots).popcount
        end
        # Field sets are nested or disjoint. Prefer the smallest witness
        # so that replacing a sibling cannot erase an independent proof.
        gaps.sort_by!(&.popcount)
        @frame.owners.map! do |region|
          bit = 1_u64 << region.slot
          vacant = (@vacant & bit) != 0
          if !vacant && (home = region.home)
            @frame.heap.try { |heap| heap.owners[region.slot] = HeapCapacity.new(home: home) }
          end
          conditional = !vacant && (@definite & bit) == 0
          # An unreserved ancestor move removes the binding outright.
          # Depth -1 blocks every descendant, including after another join.
          depth = (@present & bit).zero? ? -1 : @vacant_at[region.slot]?
          gap = gaps.find { |mask| (mask & bit) != 0 } || 0_u64
          region.copy_with(conditional: conditional, vacant_at: depth, conditional_gap: gap)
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
