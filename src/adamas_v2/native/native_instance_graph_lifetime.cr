require "bit_array"
require "./native_instance_root_loan_index"
require "./native_instance_root_loan_requests"
require "./native_instance_root_components"

module AdamasV2
  # Each possible result slot maps to one cleared donor in the same call.
  record NativeInstanceRootLoan, result_id : Int32, donors : Hash(Int32, Int32)

  # Static packing reserves each logical donor until its unconditional
  # deadline, even when a later construction or factory borrows it.
  struct NativeInstanceRootSchedule
    alias Releases = Hash(Int32, Array(Int32))

    getter releases : Releases
    getter branch_releases : Hash(Int32, Releases)
    getter loans : Hash(Int32, NativeInstanceRootLoan)

    def initialize(@releases, @branch_releases = {} of Int32 => Releases,
                   @loans = {} of Int32 => NativeInstanceRootLoan)
    end
  end

  # Replay possible references in logical allocation slots, before SROA and
  # physical slot packing. Calls are indivisible with respect to retirement.
  class NativeInstanceGraphLifetime
    MAX_CHOICE_VISITS = ProjectNativeInstanceLinkStates::MAX_TRANSFER_VISITS

    # A singleton is exact. Published sets are immutable snapshots, so a
    # later store cannot change a previously read getter or forwarded alias.
    private alias Targets = Int32 | Set(Int32)

    @charge_failed = false
    @reserved = 0
    @last : Array(Int32)
    @fields = {} of Int32 => Hash(Int32, Targets)
    @results = {} of Int32 => Targets
    @branches = {} of Int32 => NativeInstanceRootSchedule::Releases

    private def initialize(@plan : ProjectNativeInstanceEmissionPlan, @remaining : Int32,
                           @projection : Array(Int32?)?,
                           @partial : Hash(ProjectNativeInstanceMethodIR, Set(Int32))?)
      @last = Array(Int32).new(@plan.root_slot_count, -1)
    end

    def self.releases(plan : ProjectNativeInstanceEmissionPlan, *,
                      max_choice_visits : Int32 = MAX_CHOICE_VISITS) : Hash(Int32, Array(Int32))?
      analyze(plan, max_choice_visits: max_choice_visits).try(&.releases)
    end

    def self.analyze(plan : ProjectNativeInstanceEmissionPlan, *,
                     projection : Array(Int32?)? = nil,
                     partial : Hash(ProjectNativeInstanceMethodIR, Set(Int32))? = nil,
                     max_choice_visits : Int32 = MAX_CHOICE_VISITS) : NativeInstanceRootSchedule?
      raise ArgumentError.new("graph choice budget must be nonnegative") if max_choice_visits < 0
      return if plan.program.joined_thread || plan.program.foreign_retention
      new(plan, Math.min(max_choice_visits, MAX_CHOICE_VISITS), projection, partial).schedule
    end

    protected def schedule : NativeInstanceRootSchedule?
      unproved = nil
      if @plan.runtime_facts.replays_root_components?
        components = NativeInstanceRootComponents.build(@plan).try(&.partition) || return
        committed = {} of Int32 => NativeInstanceRootSchedule::Releases
        origins = {} of Int32 => Targets
        if @plan.runtime_facts.reserves_root_search?
          if @plan.runtime_facts.prices_root_deadlines?
            requests = NativeInstanceRootLoanRequests.new(@plan, @projection)
          else
            later_widths = minimum_later_widths
          end
          choices = BitArray.new(@last.size)
          floors = components.map { |component| minimum_replay_visits(component, choices) }
        end
        pending = floors.try(&.sum(0_i64)) || 0_i64
        search_cost = 0
        cheapest = Int32::MAX
        components.each_with_index do |component, index|
          if floors
            # Hold only unspent visits, and only once complete replay is
            # impossible. A failed charge never returns spent work.
            if pending > @remaining && @remaining >= cheapest
              @reserved = Math.min(@remaining, search_cost)
            end
            pending -= floors[index]
          end
          @charge_failed = false
          if replay_component(component)
            @branches.each do |id, arms|
              committed[id] = arms
              origins[id] = @results[id]
              if floors && arms.size == @results[id].as(Set(Int32)).size
                # Price a first-hit search only if a later request could
                # fit every arm. Exact deadlines and offsets still apply.
                first = @plan.invocation_root_slot(id).not_nil!
                if requests
                  width = requests.minimum_width_after(first, arms, @last) || next
                else
                  width = later_widths.not_nil![first]
                  next unless arms.each_value.all? { |drops| drops.size >= width }
                end
                cost = 1 + arms.size * (1 + width)
                cheapest = Math.min(cheapest, cost)
                search_cost += cost
              end
            end
          else
            # Only exhausted visits permit local fallback. Do not publish
            # early clears, even if the last charge failed in propagation.
            return unless @charge_failed
            excluded = unproved ||= BitArray.new(@last.size)
            component.slots.each do |slot|
              @last[slot] = component.deadline
              excluded[slot] = true
            end
          end
          # Hash#clear scans retained capacity. Do not pay for a large
          # earlier component again at every subsequent singleton.
          @branches = {} of Int32 => NativeInstanceRootSchedule::Releases
          @fields = {} of Int32 => Hash(Int32, Targets)
          @results = {} of Int32 => Targets
        end
        @reserved = 0
        @branches = committed
        @results = origins
      else
        instructions = @plan.program.instructions
        instructions.each_with_index do |instruction, index|
          case instruction
          when ProjectNativeInstanceConstructInstruction
            return unless construct(instruction, index)
          when ProjectNativeInstanceInvocation
            return unless invoke(instruction, index)
          when ProjectNativeInstanceAliasInstruction, ProjectNativeInstanceInt32LiteralInstruction,
               ProjectNativeInstanceCheckedAddInstruction, ProjectNativeInstancePutsInstruction
            # Alias operands already name the original root or SSA result.
          else
            return
          end
        end
        return unless propagate(0...@last.size, (instructions.size - 1).downto(0))
      end
      releases = NativeInstanceRootSchedule::Releases.new
      @last.each_with_index { |index, slot| (releases[index] ||= [] of Int32) << slot }
      loans = {} of Int32 => NativeInstanceRootLoan
      if (unproved.nil? || @plan.runtime_facts.reuses_proved_roots?) &&
         @plan.runtime_facts.reuses_unselected_roots? && !@branches.empty?
        return unless plan_loans(loans, unproved)
      end
      NativeInstanceRootSchedule.new(releases, @branches, loans)
    end

    # Logical ranges follow instruction order. Exclude the factory itself
    # and wholly virtual calls from the suffix of potential borrowers.
    private def minimum_later_widths : Array(Int32)
      widths = Array(Int32).new(@last.size, Int32::MAX)
      minimum = Int32::MAX
      @plan.program.instructions.reverse_each do |instruction|
        case instruction
        when ProjectNativeInstanceConstructInstruction
          minimum = 1
        when ProjectNativeInstanceInvocation
          next unless instruction.method_ir.method.result_type.kind.reference?
          first = @plan.invocation_root_slot(instruction.result_id) || next
          widths[first] = minimum
          next if minimum == 1
          count = instruction.method_ir.root_slot_count
          width = @projection ? (first...(first + count)).count { |slot| rank(slot) } : count
          minimum = width if 0 < width < minimum
        end
      end
      widths
    end

    # Read only step metadata. A direct choice between distinct fresh
    # allocations charges a guard, a two-row matrix and two origins.
    # Its immutable result costs two more visits per direct operand use.
    # Ignore nested choices, closure edges and indirect uses. Underestimating
    # can miss a loan but cannot displace a complete replay.
    private def minimum_replay_visits(component : NativeInstanceRootComponents::Component, choices : BitArray) : Int64
      visits = 0_i64
      component.steps.each do |step|
        case op = step.operation
        when ProjectNativeInstanceInvocation
          next unless choice = op.method_ir.return_choice
          next if choice.then_choice || choice.else_choice || choice.then_id == choice.else_id
          visits += 3 + 2_i64 * op.method_ir.allocation_count
          choices[@plan.invocation_root_slot(op.result_id).not_nil!] = true
        when ProjectNativeInstanceResultRef
          first = @plan.invocation_root_slot(op.value_id)
          visits += 2 if first && choices[first]
        end
      end
      visits
    end

    private def replay_component(component : NativeInstanceRootComponents::Component) : Bool
      component.steps.each do |step|
        case op = step.operation
        when ProjectNativeInstanceReference
          targets = origin(op) || return false
          return false unless touch(targets, step.index)
        when ProjectNativeInstanceConstructInstruction
          return false unless construct(op, step.index)
        when ProjectNativeInstanceInvocation
          return false unless transfer(op, step.index)
        end
      end
      propagate(component.slots, component.steps.reverse_each.map(&.index))
    end

    private alias Index = NativeInstanceRootLoanIndex
    private alias Bound = NativeInstanceRootLoanIndex::Bound

    private record Arm, slots : Array(Int32), index : Index
    private record Lender, id : Int32, arms : Hash(Int32, Arm) do
      def bound : Bound
        arms.each_value.map(&.index.bound).reduce { |a, b| a.both(b) }
      end
    end

    # One offset is reserved on every arm through the same instruction.
    private record Reservation, lender : Int32, starts : Hash(Int32, Int32), offset : Int32

    private def plan_loans(loans : Hash(Int32, NativeInstanceRootLoan), unproved : BitArray?) : Bool
      # Bound refinement even when the width and deadline maxima repeatedly
      # come from different slots. One full singleton search per logical
      # root pays for one lender, each arm and one exact match per arm.
      max_arms = @branches.each_value.max_of(&.size)
      @remaining = Math.min(@remaining, @last.size.to_i64 * (1 + 2 * max_arms)).to_i32
      index = Index.new(@branches.size) { Index::EMPTY }
      lenders = Array(Lender?).new(@branches.size, nil)
      reopen = {} of Int32 => Array(Reservation)
      next_lender = lenders.size
      factories = @plan.runtime_facts.reuses_factory_roots?
      chains = @plan.runtime_facts.relends_factory_roots?
      @plan.program.instructions.each_with_index do |instruction, position|
        if ready = reopen.delete(position)
          ready.each do |reservation|
            lender = lenders[reservation.lender].not_nil!
            lender.arms.each do |selector, arm|
              at = reservation.starts[selector] + reservation.offset
              arm.index[at] = Bound.new(arm.index[at].width, @last[arm.slots[at]])
            end
            index[reservation.lender] = lender.bound
          end
        end
        case instruction
        when ProjectNativeInstanceInvocation
          id = instruction.result_id
          if factories && next_lender < lenders.size && instruction.method_ir.method.result_type.kind.reference? &&
             (first = @plan.invocation_root_slot(id))
            # Partitioning joins the entire fresh range, even if SROA
            # removes its first slot. Only committed branches can lend.
            next if unproved.try(&.[first])
            members = (first...(first + instruction.method_ir.root_slot_count)).select { |slot| rank(slot) }
            unless members.empty?
              return @plan.runtime_facts.preserves_root_loan_prefix? unless lend_within_budget?(members, index, lenders, reopen, loans)
              next if !chains && loans.has_key?(members.first)
            end
          end
          next unless arms = @branches[id]?
          origins = @results[id]?.as?(Set(Int32)) || return false
          # The branch schedule omits arms with no conditional clears.
          next unless arms.size == origins.size
          lender = Lender.new(id, arms.transform_values { |drops| build_arm(drops) })
          next_lender -= 1
          lenders[next_lender] = lender
          index[next_lender] = lender.bound
        when ProjectNativeInstanceConstructInstruction
          next if next_lender == lenders.size
          borrower = @plan.construction_root_slot(instruction.logical_object_id)
          next if unproved.try(&.[borrower])
          return @plan.runtime_facts.preserves_root_loan_prefix? unless lend_within_budget?([borrower], index, lenders, reopen, loans)
        end
      end
      true
    end

    private def rank(slot : Int32) : Int32?
      if projection = @projection
        projection[slot]
      else
        slot
      end
    end

    # A gap in projected ranks breaks a run. Busy starts keep their static
    # width for reopening, but a negative deadline excludes the position.
    private def build_arm(slots : Array(Int32)) : Arm
      widths = Array(Int32).new(slots.size, 1)
      (slots.size - 2).downto(0) do |i|
        if rank(slots[i]).not_nil! + 1 == rank(slots[i + 1])
          widths[i] += widths[i + 1]
        end
      end
      Arm.new(slots, Index.new(slots.size) { |i| Bound.new(widths[i], @last[slots[i]]) })
    end

    # Only budget exhaustion returns false. Replay already proved all deadlines,
    # including uses in the suffix. The interrupted range has no reservations
    # and stays in the static packing along with every later request.
    private def lend_within_budget?(members, index, lenders, reopen, loans) : Bool
      width = members.size
      first_deadline = @last[members.first]
      index.each_candidate(width, first_deadline) do |candidate|
        return false unless charge
        next unless candidate
        lender = lenders[candidate].not_nil!
        starts = {} of Int32 => Int32
        lender.arms.each do |selector, arm|
          return false unless charge
          arm.index.each_candidate(width, first_deadline) do |pos|
            unless pos
              return false unless charge
              next
            end
            base = rank(arm.slots[pos]).not_nil!
            fits = members.each_with_index.all? do |member, offset|
              return false unless charge
              at = pos + offset
              rank(arm.slots[at]) == base + offset && arm.index[at].deadline >= @last[member]
            end
            next unless fits
            starts[selector] = pos
            break
          end
          break unless starts.has_key?(selector)
        end
        next unless starts.size == lender.arms.size

        # Publish atomically after matching every offset on every arm.
        members.each_with_index do |member, offset|
          donors = {} of Int32 => Int32
          lender.arms.each do |selector, arm|
            at = starts[selector] + offset
            donors[selector] = arm.slots[at]
            arm.index[at] = Bound.new(arm.index[at].width, -1)
          end
          (reopen[@last[member] + 1] ||= [] of Reservation) << Reservation.new(candidate, starts, offset)
          loans[member] = NativeInstanceRootLoan.new(lender.id, donors)
        end
        index[candidate] = lender.bound
        break
      end
      true
    end

    private def construct(instruction : ProjectNativeInstanceConstructInstruction, index : Int32) : Bool
      slot = @plan.construction_root_slot(instruction.logical_object_id)
      @last[slot] = index
      arguments = instruction.initial_values
      arguments.each do |arg|
        @last[@plan.construction_root_slot(arg.slot)] = index if arg.is_a?(ProjectNativeInstanceRootRef)
      end
      instruction.initializer.field_writes.each do |write|
        next unless write.field.value_type.kind.reference?
        target = slot
        unless write.value_id == 0
          ref = arguments[write.value_id - 1].as?(ProjectNativeInstanceRootRef) || return false
          target = @plan.construction_root_slot(ref.slot)
        end
        (@fields[slot] ||= {} of Int32 => Targets)[write.field.index] = target
      end
      true
    end

    private def origin(reference : ProjectNativeInstanceReference) : Targets?
      case reference
      when ProjectNativeInstanceRootRef   then @plan.construction_root_slot(reference.slot)
      when ProjectNativeInstanceResultRef then @results[reference.value_id]?
      end
    end

    private def charge(count : Int = 1) : Bool
      if count > @remaining - @reserved
        @charge_failed = true
        return false
      end
      @remaining -= count.to_i32
      true
    end

    # Exact transfers are linear and free in the main replay. Inside an
    # alternative's closure even a singleton edge can be visited repeatedly.
    private def visit(targets : Targets, *, per_origin : Bool = false, & : Int32 ->) : Bool
      if targets.is_a?(Int32)
        return false if per_origin && !charge
        yield targets
      else
        return false unless charge(targets.size)
        targets.each { |slot| yield slot }
      end
      true
    end

    private def touch(targets : Targets, index : Int32) : Bool
      visit(targets) { |slot| @last[slot] = index }
    end

    private def compact(slots : Set(Int32)) : Targets
      slots.size == 1 ? slots.first : slots
    end

    private def read_field(owners : Targets, field : Int32) : Targets?
      return @fields[owners]?.try(&.[field]?) if owners.is_a?(Int32)
      found = Set(Int32).new
      complete = visit(owners) do |owner|
        targets = @fields[owner]?.try(&.[field]?) || return
        return unless visit(targets) { |slot| found << slot }
      end
      compact(found) if complete
    end

    private def write_field(owners : Targets, field : Int32, value : Targets, index : Int32) : Bool
      visit(owners) do |owner|
        fields = @fields[owner]? || return false
        old = fields[field]? || return false
        if owners.is_a?(Int32)
          # The replaced edge was live through the complete setter.
          return false unless touch(old, index)
          fields[field] = value
        else
          # Only one candidate is actually written. Any other one keeps
          # its old edge. A later definite store may kill both possibilities.
          merged = Set(Int32).new
          return false unless visit(old) { |slot| merged << slot }
          return false unless visit(value) { |slot| merged << slot }
          fields[field] = compact(merged)
        end
      end
    end

    private def invoke(call : ProjectNativeInstanceInvocation, index : Int32) : Bool
      receiver = origin(call.receiver) || return false
      return false unless touch(receiver, index)
      ir = call.method_ir
      first = @plan.invocation_root_slot(call.result_id)
      call.argument_count.times do |i|
        value = call.argument_at(i)
        next unless value.is_a?(ProjectNativeInstanceReference)
        slots = origin(value) || return false
        return false unless touch(slots, index)
        return false unless first || ir.reference_tail || ir.forwarded_reference_formal
      end
      transfer(call, index)
    end

    # Operand uses are accounted for separately. Resolve only references
    # consumed by this transfer, since other components can replay later.
    private def transfer(call : ProjectNativeInstanceInvocation, index : Int32) : Bool
      ir = call.method_ir
      if first = @plan.invocation_root_slot(call.result_id)
        ir.root_slot_count.times { |offset| @last[first + offset] = index }
        # Scalar-returning methods only link fresh objects inside this call.
        return true unless ir.method.result_type.kind.reference?
        return factory(call, first)
      elsif tail = ir.reference_tail
        return false if tail.call
        if store = tail.store
          receiver = origin(call.receiver) || return false
          argument = call.argument.as?(ProjectNativeInstanceReference) || return false
          value = origin(argument) || return false
          return false unless write_field(receiver, store.field.index, value, index)
        end
      elsif formal = ir.forwarded_reference_formal
        input = formal.value_id == 0 ? call.receiver : call.argument
        return false unless input.is_a?(ProjectNativeInstanceReference)
        @results[call.result_id] = origin(input) || return false
      elsif read = ir.reference_getter_read
        # Snapshot the identity now. Re-reading the field at a later SSA
        # use would follow a replacement instead of the saved reference.
        receiver = origin(call.receiver) || return false
        target = read_field(receiver, read.field.not_nil!.index) || return false
        @results[call.result_id] = target
        return false unless touch(target, index)
      elsif ir.method.result_type.kind.reference?
        return false
      end
      true
    end

    # The sealed arms name fresh allocations of this invocation, or for a
    # store its arguments, each with all its possible targets. Internal
    # branch IDs are representatives only. Follow every leaf, even when
    # several tests use the same parameter or name the same allocation.
    private def alternatives(choice : ProjectNativeInstanceIRReferenceChoice, values : Hash(Int32, Targets)) : Targets?
      slots = Set(Int32).new
      choice.each_guard do |guard|
        return unless charge
        { {guard.then_id, guard.then_choice}, {guard.else_id, guard.else_choice} }.each do |id, nested|
          next if nested
          targets = values[id]? || return
          return unless visit(targets) { |slot| slots << slot }
        end
      end
      compact(slots) unless slots.empty?
    end

    private def factory(call : ProjectNativeInstanceInvocation, first : Int32) : Bool
      ir = call.method_ir
      values = {} of Int32 => Targets
      call.argument_count.times do |i|
        arg = call.argument_at(i)
        if arg.is_a?(ProjectNativeInstanceReference)
          values[i + 1] = origin(arg) || return false
        end
      end
      result = replay_factory(ir, first, values) || return false
      if ir.return_choice
        if @plan.runtime_facts.releases_unselected_roots? && result.is_a?(Set(Int32))
          return false unless plan_branches(call, first, result)
        end
      else
        return false unless result == @plan.invocation_result_root_slot(call.result_id)
      end
      @results[call.result_id] = result
      true
    end

    # Map a method's sealed SSA namespace into the logical range that starts
    # at first: its own objects, then the range of each factory that it calls.
    # All intermediate targets are protected until the main call returns.
    #
    # The slots of a call in main follow the source order, and the projection
    # retires those of virtual objects. A nested range keeps all its slots.
    # Its callee fills them from the start with physical objects, so virtual
    # objects take the slots after those.
    private def replay_factory(ir : ProjectNativeInstanceMethodIR, first : Int32, values : Hash(Int32, Targets), *,
                               nested : Bool = false) : Targets?
      virtual = @partial.try(&.[ir]?) if nested
      own = [] of Int32
      physical = first
      unwritten = first + ir.allocation_count - (virtual.try(&.size) || 0)
      nested_first = first + ir.allocation_count
      nested_end = nested_first
      fresh = ->(slot : Int32) { own.includes?(slot) || nested_first <= slot < nested_end }
      ir.operations.each do |op|
        case op.kind
        when .allocate?
          id = op.result_id.not_nil!
          if virtual.try(&.includes?(id))
            own << unwritten
            unwritten += 1
          else
            own << physical
            physical += 1
          end
          values[id] = own.last
        when .initialize_field?
          field = op.field.not_nil!
          next unless field.value_type.kind.reference?
          owner = values[op.receiver_id.not_nil!]?.as?(Int32) || return
          return unless fresh.call(owner)
          target = values[op.left_id.not_nil!]? || return
          (@fields[owner] ||= {} of Int32 => Targets)[field.index] = target
        when .call_int32?
          nested = op.scalar_call.not_nil!
          next unless id = nested.reference_id
          store = nested.target.local_reference_setter || return
          # A nested factory can return one of several objects. A store to an
          # unknown one of them has no exact transfer here.
          owner = values[op.receiver_id.not_nil!]?.as?(Int32) || return
          return unless fresh.call(owner)
          target = if choice = nested.choice
                     alternatives(choice, values) || return
                   else
                     values[id]? || return
                   end
          fields = @fields[owner]? || return
          fields[store.field.index] = target
        when .call_factory?
          factory = op.factory_call.not_nil!
          # Main and each caller can lower one method separately. Replay the
          # body that the emitter calls, which is also the key of @partial.
          index = @plan.program.method_index?(factory.target.method) || return
          target = @plan.program.method_ir_at(index)
          # Unlike the body that main calls, nested bodies can repeat for each
          # level, so their operations are not free.
          return unless charge(target.operations.size)
          arguments = {} of Int32 => Targets
          factory.each_with_index do |argument, i|
            next unless id = argument.reference_id
            arguments[i + 1] = values[id]? || return
          end
          values[op.result_id.not_nil!] = replay_factory(target, nested_end, arguments, nested: true) || return
          nested_end += target.shared_root_offset
        when .return_value?
          if choice = op.return_choice
            return alternatives(choice, values)
          end
          result = values[op.left_id.not_nil!]?
          index = ir.returned_allocation_index || return
          return result if result == own[index]?
          return
        else
          return
        end
      end
      nil
    end

    # Take the snapshot here, before later setters in main can sever an
    # edge. Only the selected fresh result escapes this sealed invocation.
    # All stores have fresh receivers, so older arguments cannot lead back.
    private def plan_branches(call : ProjectNativeInstanceInvocation, first : Int32, origins : Set(Int32)) : Bool
      count = call.method_ir.shared_root_offset
      # Reserve the full alternatives x fresh slots matrix before expansion.
      # This also bounds the number of conditional stores in the emitted IR.
      return false unless charge(count.to_i64 * origins.size)
      fresh = first...(first + count)
      reachable = {} of Int32 => Set(Int32)
      candidates = Set(Int32).new
      origins.each do |origin|
        return false unless fresh.includes?(origin)
        return false unless charge
        seen = reachable[origin] = Set{origin}
        pending = [origin]
        until pending.empty?
          slot = pending.pop
          candidates << slot
          next unless fields = @fields[slot]?
          fields.each_value do |targets|
            complete = visit(targets, per_origin: true) do |target|
              next if target < first
              return false unless fresh.includes?(target)
              pending << target if seen.add?(target)
            end
            return false unless complete
          end
        end
      end
      arms = NativeInstanceRootSchedule::Releases.new
      reachable.each do |origin, seen|
        drops = fresh.select { |slot| candidates.includes?(slot) && !seen.includes?(slot) && rank(slot) }
        arms[origin] = drops unless drops.empty?
      end
      @branches[call.result_id] = arms unless arms.empty?
      true
    end

    # Only final edges remain. Both endpoints were live when each edge
    # was installed. Visit the latest seeds first, so each reachable slot
    # (including a cycle) has its maximum deadline on the first visit.
    private def propagate(slots, indices) : Bool
      seeds = {} of Int32 => Array(Int32)
      slots.each do |slot|
        index = @last[slot]
        return false if index < 0
        (seeds[index] ||= [] of Int32) << slot
      end
      indices.each do |index|
        next unless pending = seeds.delete(index)
        until pending.empty?
          slot = pending.pop
          next if @last[slot] > index
          next unless fields = @fields[slot]?
          fields.each_value do |targets|
            complete = visit(targets) do |target|
              next if @last[target] >= index
              @last[target] = index
              pending << target
            end
            return false unless complete
          end
        end
      end
      seeds.empty?
    end
  end
end
