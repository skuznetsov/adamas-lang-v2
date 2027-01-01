require "./heap_advice"

module AdamasV2
  record SchedulerHeapSite, location : SchedulerLocation, operation : String, capacity_bytes : Int64?

  record SchedulerHeapExplanation, peak_bytes : Int64?, reason : String, transfers : Int32, sites : Array(SchedulerHeapSite),
    evidence : SchedulerHeapEvidence? = nil, owner_slots : Int32 = 1 do
    def self.empty(owner_slots : Int32 = 1) : self
      new(0_i64, "no reachable ByteBuffer allocation", 0, [] of SchedulerHeapSite, owner_slots: owner_slots)
    end
  end

  private class SchedulerProgram
    # A worker can be invoked with different capacities. Keep the operand
    # symbolic until the caller and (for a move) the incoming owner are known.
    private record HeapCapacity, literal : Int32? = nil, parameter : Int32? = nil, incoming : Int32? = nil, encoded : String? = nil, home : OwnerHome? = nil do
      def resolve(args : Array(Int64?), incoming_owners : Array(Int64?), byte_bounds : Hash(String, Int32)) : Int64?
        # Earlier snapshots, including allocations at the top of a
        # loop, must cover later generations of the same stored leaf.
        # Moving between fields can form cycles. Visit each home once.
        if root = home
          pending = [root]
          seen = Set(OwnerHome).new
          maximum = 0_i64
          budget = 4096
          while current = pending.pop?
            next unless seen.add?(current)
            budget -= current.capacities.size
            return nil if budget < 0
            current.capacities.each do |cap|
              if source = cap.home
                pending << source
              else
                size = cap.resolve(args, incoming_owners, byte_bounds)
                return nil unless size
                maximum = Math.max(maximum, size)
              end
            end
          end
          return maximum
        end
        if domain = encoded
          return Math.max(1, byte_bounds[domain]).to_i64
        end
        if incoming_slot = incoming
          return incoming_owners[incoming_slot]?
        end
        if slot = parameter
          return args[slot]?
        end
        literal.try { |n| Math.max(0_i64, n.to_i64) }
      end
    end

    private alias HeapOwnerSnapshot = Array(Tuple(Int32, HeapCapacity))
    private record HeapAllocation, location : SchedulerLocation, operation : String, capacity : HeapCapacity,
      owners : HeapOwnerSnapshot

    # Values and locals retain only a reference to the launch they name.
    private class HeapLaunch
      getter pc : Int32, target : NodeRef, args : Array(HeapCapacity)?, retained : HeapOwnerSnapshot,
        moved : HeapOwnerSnapshot
      getter depth : Int32, scopes : Int32

      def initialize(@pc, @target, @args, @retained, @moved, @depth, @scopes)
      end
    end

    private record HeapJoin, pc : Int32
    private record HeapDrain, start : Int32
    private record HeapLoop, start : Int32, edit : SchedulerHeapEdit?

    private class HeapBody
      getter events = [] of HeapAllocation | HeapLaunch | HeapJoin | HeapDrain | HeapLoop
      getter owners = {} of Int32 => HeapCapacity
      property pending = HeapCapacity.new
    end

    @heap_analysis : HeapAnalysis?

    private def heap_capacity(node : SyntaxNode) : HeapCapacity
      if node.kind.var?
        return @frame.locals[node.name]?.try(&.capacity) || HeapCapacity.new
      end
      HeapCapacity.new(node.integer_literal.try(&.int32_value))
    end

    # A future helper or inline expansion must join the event graph before
    # it can allocate or launch. A missing body cannot prove a zero charge.
    private def heap_body : HeapBody?
      return unless @heap_analysis
      @frame.heap || raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure,
        "missing task body for heap analysis", span)
    end

    private def heap_allocation(node : SyntaxNode, size : SyntaxNode, operation : String) : Nil
      heap_allocation(node, heap_capacity(size), operation) if @heap_analysis
    end

    private def heap_allocation(node : SyntaxNode, capacity : HeapCapacity, operation : String) : Nil
      return unless heap = heap_body
      heap.pending = capacity
      owners = heap.owners.to_a.sort_by(&.[0])
      heap.events << HeapAllocation.new(@facts.not_nil!.location(node), operation, heap.pending, owners)
    end

    private def heap_launch(pc : Int32, target : NodeRef, call : SyntaxNode? = nil,
                            moved : Array(Int32) = [] of Int32) : HeapLaunch?
      return unless heap = heap_body
      args = call.try { |node| children(node).map { |arg| heap_capacity(arg) } }
      incoming = moved.map { |slot| {slot, heap.owners[slot]? || HeapCapacity.new} }
      moved.each { |slot| heap.owners.delete(slot) }
      retained = heap.owners.to_a.sort_by(&.[0])
      launch = HeapLaunch.new(pc, target, args, retained, incoming, @frame.depth, @frame.scopes.size)
      heap.events << launch
      launch
    end

    private def heap_join(task : Value) : Nil
      return unless launch = task.launch
      return unless launch.depth == @frame.depth && launch.scopes == @frame.scopes.size
      # A back edge can skip a later join. The immediate successor of
      # a worker launch has no intervening branch, break or next.
      return if @frame.loop_head && @cases.size != launch.pc + 1
      @frame.heap.try(&.events.push(HeapJoin.new(launch.pc)))
    end

    # These events describe only admitted lowering operations. They never
    # alter the dispatcher, the frame layout or the no-alloc proof.
    private class HeapAnalysis
      getter root = HeapBody.new
      getter edits = Set(SchedulerHeapEdit).new
      getter writes = Hash(Tuple(NodeRef?, String), Int32).new(0)
      @bodies = {} of NodeRef => HeapBody
      @sites = {} of SchedulerLocation => SchedulerHeapSite
      @moves = Set(Tuple(Int32, Int32)).new
      @byte_bounds = {} of String => Int32
      @largest = 0_i64
      @repeated = false
      @unknown = false
      @drain_hazard = false
      # Bound analysis independently of the amount of work a program
      # can launch over time. A truncated traversal cannot prove a cap.
      MAX_EVENTS = 65_536
      @remaining = MAX_EVENTS

      def initialize(tree : SyntaxTree)
        # Assignments invalidate facts across branches and loop iterations.
        # Inline tasks can capture locals. Named workers have separate bindings.
        entry = tree.root_c_exports.first?.try(&.ref)
        pending = [{tree.root, nil.as(NodeRef?)}]
        while item = pending.pop?
          ref, worker = item
          node = tree.resolve(ref)
          # A new inner drain can retarget cancellation or wait for a
          # peer whose send/receive happens only after this iteration.
          case node.kind
          when .break?, .next?, .return?, .failure_return?, .try_propagation?
            @drain_hazard = true
          when .call?
            @drain_hazard = true if node.name.in?("cancel", "send", "send_for", "receive", "receive_for",
                                      "receive_or", "close", "select", "select_for")
          end
          if node.kind.function_def? || node.kind.method_def?
            worker = ref unless ref == entry
          elsif node.kind.assign? || node.kind.op_assign?
            target = tree.resolve(node.children.first)
            @writes[{worker, target.name.not_nil!}] += 1 if target.kind.var?
          end
          node.children.each { |child| pending << {child, worker} }
        end
      end

      def body(ref : NodeRef) : HeapBody
        @bodies[ref] = HeapBody.new
      end

      def explanation(slots : Int32, owner_slots : Int32, steps : Array(String), observable_waits : Bool,
                      @byte_bounds : Hash(String, Int32)) : SchedulerHeapExplanation
        @remaining = MAX_EVENTS
        result = evaluate(root, [] of Int64?, [] of Int64?, 0)
        sites = @sites.values.sort_by { |site| {site.location.path, site.location.start_byte} }
        if @remaining < 0
          return SchedulerHeapExplanation.new(nil, "task expansion limit reached, allocation and transfer sites may be incomplete",
            @moves.size, sites, owner_slots: owner_slots)
        end
        return SchedulerHeapExplanation.empty(owner_slots) if sites.empty?
        if @unknown
          return SchedulerHeapExplanation.new(nil, "ByteBuffer capacity depends on a runtime value", @moves.size, sites,
            owner_slots: owner_slots)
        end
        # Every live owner uses a distinct slot. Repeated launches that
        # survive a back edge can fill every slot with the largest payload.
        limit = slots.to_i64 * @largest * owner_slots.to_i64
        peak = @repeated ? limit : Math.min(result.peak, limit)
        reason = if @repeated
                   if owner_slots == 1
                     "repeated launches bounded by task slots and largest capacity"
                   else
                     "repeated launches bounded by task slots, owner slots and largest capacity"
                   end
                 else
                   "upper bound on overlapping ByteBuffer capacities"
                 end
        evidence = if owner_slots == 1
                     SchedulerHeapEvidence.new(edits.to_a, steps, @drain_hazard || observable_waits)
                   end
        SchedulerHeapExplanation.new(peak, reason, @moves.size, sites, evidence, owner_slots)
      end

      private record Usage, peak : Int64, residual : Int64

      private def capacity_bytes(owners : HeapOwnerSnapshot, args : Array(Int64?), incoming : Array(Int64?)) : Int64
        owners.sum(0_i64) do |(_, capacity)|
          size = capacity.resolve(args, incoming, @byte_bounds)
          @unknown = true unless size
          size || 0_i64
        end
      end

      private def incoming_bytes(incoming : Array(Int64?)) : Int64
        incoming.sum(0_i64) do |size|
          @unknown = true unless size
          size || 0_i64
        end
      end

      private def allocation(event : HeapAllocation, args : Array(Int64?), incoming : Array(Int64?)) : Int64
        size = event.capacity.resolve(args, incoming, @byte_bounds)
        @unknown = true unless size
        request = size || 0_i64
        @largest = Math.max(@largest, request)
        if previous = @sites[event.location]?
          old = previous.capacity_bytes
          size = old && size ? Math.max(old, size) : nil
        end
        @sites[event.location] = SchedulerHeapSite.new(event.location, event.operation, size)
        request
      end

      private def evaluate(body : HeapBody, args : Array(Int64?), incoming : Array(Int64?), depth : Int32) : Usage
        @remaining -= body.events.size + 1
        if depth > 64 || @remaining < 0
          @remaining = -1
          return Usage.new(0_i64, 0_i64)
        end
        peak = incoming_bytes(incoming)
        active = {} of Int32 => Usage
        live = residual = 0_i64
        body.events.each do |event|
          case event
          when HeapAllocation
            held = capacity_bytes(event.owners, args, incoming)
            peak = Math.max(peak, live + held + allocation(event, args, incoming))
          when HeapLaunch
            retained = capacity_bytes(event.retained, args, incoming)
            moved = event.moved.map do |(slot, capacity)|
              size = capacity.resolve(args, incoming, @byte_bounds)
              @unknown = true unless size
              @moves << {event.pc, slot}
              size
            end
            # An inline block copies scalar bindings from this activation.
            actual = event.args.try(&.map(&.resolve(args, incoming, @byte_bounds))) || args
            child = evaluate(@bodies[event.target], actual, moved, depth + 1)
            return Usage.new(0_i64, 0_i64) if @remaining < 0
            active[event.pc] = child
            live += child.peak
            peak = Math.max(peak, live + retained)
            # An early return before a join can leave unscoped children alive.
            residual += child.peak if event.scopes == 0
          when HeapJoin
            if child = active[event.pc]?
              live -= child.peak - child.residual
              active[event.pc] = Usage.new(child.residual, child.residual)
            end
          when HeapDrain
            active.reject! { |pc, _| pc >= event.start }
            live = active.each_value.sum(0_i64, &.peak)
          when HeapLoop
            if active.any? { |pc, usage| pc >= event.start && usage.peak > 0 }
              @repeated = true
              event.edit.try { |edit| edits << edit }
            end
          end
        end
        Usage.new(peak, Math.min(peak, residual))
      end
    end
  end
end
