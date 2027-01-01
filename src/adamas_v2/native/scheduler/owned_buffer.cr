module AdamasV2
  private class SchedulerProgram
    # A refillable field reserves its slot across moves. Other moves
    # rebind the existing slot and update its cleanup order.
    # A nil name reserves the slot while later operands can still fail.
    # vacant_at also records the shallowest possible loss on a conditional
    # leaf. A conditional gap names a set with a vacancy on every path.
    # Only a destination covering the entire set may use that fact.
    private record OwnedRegion, slot : Int32, name : String?, offset : Int32,
      depth : Int32, loop_head : Int32?, scopes : Int32, conditional : Bool = false,
      home : OwnerHome? = nil, vacant_at : Int32? = nil, conditional_gap : UInt64 = 0_u64 do
      def vacant : Bool
        !conditional && !vacant_at.nil?
      end

      def proves_gap_in?(slots : UInt64) : Bool
        !conditional_gap.zero? && (conditional_gap & slots) == conditional_gap
      end
    end

    private def add_owner(slot : Int32, name : String?, offset : Int32) : Nil
      @owner_slots = Math.max(@owner_slots, slot + 1)
      @frame.owners << OwnedRegion.new(slot, name, offset, @frame.depth, @frame.loop_head, @frame.scopes.size)
    end

    private def available_owner(node : SyntaxNode) : Int32
      (0...64).find { |id| @frame.owners.none? { |r| r.slot == id } } ||
        reject(node, "a task can own at most 64 buffers at once, including slots reserved for field initialization")
    end

    # Reserve only on the successful edge of try. A failed allocation
    # never adds a destructor, even for a partially built aggregate.
    private def reserve_owner(node : SyntaxNode, refill : Int32?) : Int32
      slot = refill || available_owner(node)
      add_owner(slot, nil, 0) unless refill
      @frame.heap.try { |heap| heap.owners[slot] = heap.pending }
      slot
    end

    private def bind_owned(target : SyntaxNode, kind : Kind, slots : Array(Int32), block_end : Int64) : Nil
      name = target.name.not_nil!
      root = root_written?(target, block_end)
      kind.owner_offsets.each_with_index do |offset, i|
        index = @frame.owners.index { |r| r.slot == slots[i] }.not_nil!
        region = @frame.owners[index]
        bound = region.copy_with(name: name, offset: offset, depth: @frame.depth,
          loop_head: @frame.loop_head, scopes: @frame.scopes.size)
        @frame.owners[index] = bound.copy_with(home: field_home(name, kind, bound, root))
      end
    end

    private def owning_block?(region : OwnedRegion) : Bool
      region.depth == @frame.depth && region.scopes == @frame.scopes.size && region.loop_head == @frame.loop_head
    end

    private def advice_owner_name : String?
      return unless @frame.owners.size == 1
      region = @frame.owners.first
      region.name if !region.conditional && !region.home && owning_block?(region)
    end

    private def emit_drops(regions : Array(OwnedRegion)) : Nil
      if code = drop_code(regions)
        emit(code)
      end
    end

    private def drop_code(regions : Array(OwnedRegion)) : String?
      regions = regions.reject(&.vacant)
      return if regions.empty?
      if regions.size > 1 && regions.any?(&.home)
        # Different paths can register the same field at different times.
        mask = regions.reduce(0_u64) { |bits, region| bits | (1_u64 << region.slot) }
        return "ad_owned_drop_mask(r, t, UINT64_C(#{mask}));"
      end
      regions.reverse.map { |region| "ad_owned_drop(r, t, #{region.slot});" }.join(" ")
    end

    private def forget_owners(regions : Array(OwnedRegion)) : Nil
      regions.each do |region|
        @frame.owners.delete(region)
        @frame.heap.try { |heap| heap.owners.delete(region.slot) }
      end
    end

    private def owned_buffer?(node : SyntaxNode) : Bool
      node.kind.var? && owner_place(node).try(&.kind) == Kind::OwnedBytes
    end

    private def owned_operation?(node : SyntaxNode, operation : String) : Bool
      node.kind.call? && node.name == operation && node.child_count == 1 &&
        node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized) &&
        !!owner_place(children(node).first).try(&.kind.owns_buffer?)
    end

    private def consume_owned(node : SyntaxNode, *, release = false, transfer = false) : Array(OwnedRegion)
      place = owner_place(node).not_nil!
      regions = release ? definite_regions(node, place) : require_complete(node, place)
      if regions.any? { |region| @frame.borrowed_slot?(region.slot) }
        reject(node, "cannot move or release a buffer while a byte slice is borrowed or a struct loan is live")
      end
      unless @frame.depth == @frame.owner_statement_depth
        reject(node, "a buffer cannot move or release in a loop test or short-circuit operand")
      end
      if refillable?(place, regions.first)
        if release
          # Closing a partial subtree also closes its prior leaf holes.
          @frame.owners.map! { |r| place.covers?(r) ? r.copy_with(vacant_at: place.depth) : r }
          return regions
        end
        return extract_fields(node, regions, transfer, place.depth)
      end
      if release
        @frame.owners.reject! { |r| r.vacant && place.covers?(r) }
        return regions
      end
      # Reorder immediately, before evaluating the next constructor field.
      # The runtime must agree even on an interrupted or cancelled path.
      if @frame.owners.size > 1
        emit(regions.map { |region| "ad_owned_touch(t, #{region.slot});" }.join(" "))
      end
      regions.each do |region|
        @frame.owners.delete(region)
        @frame.owners << region.copy_with(name: nil)
      end
      regions
    end

    private def select_owner(slot : Int32?) : String
      slot ? "if (!ad_owned_select(t, #{slot})) { ad_fail(r, AD_INVALID, #{slot}); return; } " : ""
    end

    private def prepare_owned(node : SyntaxNode, allow_outcome : Bool) : Nil
      unproven(node, "#{node.name} allocates a ByteBuffer") if no_alloc?
      reject(node, "an owned buffer requires match or try") unless allow_outcome
      # A fresh slot cannot alias an existing owned view. A pooled or
      # external view has no slot and still requires exclusive storage.
      if @frame.read_buffer || @frame.helper_return || @frame.borrowed_pool?
        reject(node, "an owned buffer requires an exclusive task buffer")
      end
      unless @types[type_key(node, Kind::AllocationError.name)]? == Kind::AllocationError
        reject(node, "an owned buffer requires the built-in AllocationError")
      end
      @frame.uses_owned_buffer = true
      @has_read_buffer = @has_owned_buffer = true
    end

    private def owned_new(node : SyntaxNode, args : Array(SyntaxNode), allow_outcome : Bool, refill : Int32?) : Value
      prepare_owned(node, allow_outcome)
      reject(node, "ByteBuffer.new requires one Int32 capacity") unless args.size == 1
      capacity = integer(args.first)
      heap_allocation(node, args.first, "ByteBuffer.new")
      output(node, outcome_type(Kind::AllocationError, Kind::OwnedBytes)) do |dst|
        "#{select_owner(refill || available_owner(node))}ad_owned_new(r, t, #{capacity}, #{dst});"
      end
    end

    private def owned_read(site : SyntaxNode, node : SyntaxNode, allow_outcome : Bool, refill : Int32?) : Value
      prepare_owned(node, allow_outcome)
      args = children(node)
      reject(node, "await #{node.name} requires one Int32 count") unless args.size == 2
      object = expression(args.first)
      reject(args.first, "await #{node.name} requires a descriptor") unless object.kind.descriptor?
      limit = integer(args.last)
      heap_allocation(site, args.last, node.name.not_nil!)
      descriptor_access(args.first, object.descriptor_slot.not_nil!, false)
      exact = node.name == "read_exactly"
      io_error = exact ? Kind::ExactReadError : Kind::ReadError
      unless @types[type_key(node, io_error.name)]? == io_error
        reject(node, "await #{node.name} requires the built-in #{io_error.name}")
      end
      error = union_type(node, [Kind::AllocationError, io_error])
      @has_read = @has_exact_read = true
      explain_await(site, node, Kind::Task, "io", error, Kind::OwnedBytes) if @facts
      output(node, outcome_type(error, Kind::OwnedBytes)) do |dst|
        "#{select_owner(refill || available_owner(node))}ad_owned_read(r, t, #{object.code}, #{dst}, #{limit}, #{exact ? 1 : 0});"
      end
    end
  end
end
