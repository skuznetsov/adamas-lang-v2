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

      # Only whole-local writes reserve every slot across all branches.
      # Group by the enclosing binding, never by the type of its fields.
      private record Root, slots : UInt64 = 0_u64, minimum : Int32 = Int32::MAX
      @roots = {} of String => Root

      def initialize(@frame : Frame)
        @entry = @frame.owners.dup
        @capacities = @frame.heap.try(&.owners.dup)
        @entry.each do |region|
          next unless region.home.try(&.depth) == 0
          name = region.name.not_nil!
          root = @roots[name]? || Root.new
          @roots[name] = Root.new(root.slots | (1_u64 << region.slot))
        end
      end

      def unchanged?(owners : Array(OwnedRegion)) : Bool
        owners == @entry
      end

      def edge(owners : Array(OwnedRegion)) : Nil
        @continues = true
        live = empty = gaps = 0_u64
        owners.each do |region|
          bit = 1_u64 << region.slot
          if depth = region.vacant_at
            # A whole move on either path requires a whole replacement.
            @vacant_at[region.slot] = Math.min(@vacant_at[region.slot]? || depth, depth)
            empty |= bit
            next
          end
          gaps |= bit if region.conditional_gap
          @possible |= bit
          live |= bit unless region.conditional
        end
        @definite &= live
        @vacant &= empty
        @roots.each do |name, root|
          # An inner join can guarantee one more vacancy among the
          # conditional leaves. Count that fact only once per root.
          missing = (empty & root.slots).popcount.to_i
          missing += 1 unless (gaps & root.slots).zero?
          @roots[name] = root.copy_with(minimum: missing) if missing < root.minimum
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
        # beyond all common holes survives such a write as a root fact.
        gaps = 0_u64
        @roots.each_value do |root|
          gaps |= root.slots if root.minimum > (@vacant & root.slots).popcount
        end
        @frame.owners.map! do |region|
          bit = 1_u64 << region.slot
          vacant = (@vacant & bit) != 0
          if !vacant && (home = region.home)
            @frame.heap.try { |heap| heap.owners[region.slot] = HeapCapacity.new(home: home) }
          end
          conditional = !vacant && (@definite & bit) == 0
          region.copy_with(conditional: conditional, vacant_at: vacant ? @vacant_at[region.slot] : nil,
            conditional_gap: conditional && (gaps & bit) != 0)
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
