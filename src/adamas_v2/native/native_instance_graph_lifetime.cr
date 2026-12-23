require "./project_native_instance_emission_plan"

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

    @last : Array(Int32)
    @fields = {} of Int32 => Hash(Int32, Targets)
    @results = {} of Int32 => Targets
    @branches = {} of Int32 => NativeInstanceRootSchedule::Releases

    private def initialize(@plan : ProjectNativeInstanceEmissionPlan, @remaining : Int32,
                           @projection : Array(Int32?)?)
      @last = Array(Int32).new(@plan.root_slot_count, -1)
    end

    def self.releases(plan : ProjectNativeInstanceEmissionPlan, *,
                      max_choice_visits : Int32 = MAX_CHOICE_VISITS) : Hash(Int32, Array(Int32))?
      analyze(plan, max_choice_visits: max_choice_visits).try(&.releases)
    end

    def self.analyze(plan : ProjectNativeInstanceEmissionPlan, *,
                     projection : Array(Int32?)? = nil,
                     max_choice_visits : Int32 = MAX_CHOICE_VISITS) : NativeInstanceRootSchedule?
      raise ArgumentError.new("graph choice budget must be nonnegative") if max_choice_visits < 0
      return if plan.program.joined_thread || plan.program.foreign_retention
      new(plan, Math.min(max_choice_visits, MAX_CHOICE_VISITS), projection).schedule
    end

    protected def schedule : NativeInstanceRootSchedule?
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
      releases = propagate(instructions.size) || return
      loans = {} of Int32 => NativeInstanceRootLoan
      if @plan.runtime_facts.reuses_unselected_roots? && !@branches.empty?
        return unless plan_loans(loans)
      end
      NativeInstanceRootSchedule.new(releases, @branches, loans)
    end

    # A loan occupies each donor through the borrower's own deadline, even
    # if the borrower clears it earlier. Every subloan fits that same window.
    # Only siblings on the same arm need a conflict check.
    private def plan_loans(loans : Hash(Int32, NativeInstanceRootLoan)) : Bool
      sources = [] of Int32
      busy = {} of Tuple(Int32, Int32) => Int32
      factories = @plan.runtime_facts.reuses_factory_roots?
      chains = @plan.runtime_facts.relends_factory_roots?
      @plan.program.instructions.each_with_index do |instruction, index|
        case instruction
        when ProjectNativeInstanceInvocation
          id = instruction.result_id
          if factories && !sources.empty? && instruction.method_ir.method.result_type.kind.reference? &&
             (first = @plan.invocation_root_slot(id))
            members = (first...(first + instruction.method_ir.allocation_count)).select { |slot| rank(slot) }
            unless members.empty?
              return false unless lend(members, index, sources, busy, loans)
              # The next loan refers only to this call's slot addresses.
              next if !chains && loans.has_key?(members.first)
            end
          end
          next unless arms = @branches[id]?
          origins = @results[id]?.as?(Set(Int32)) || return false
          # The branch schedule omits arms with no conditional clears.
          sources << id if arms.size == origins.size
        when ProjectNativeInstanceConstructInstruction
          next if sources.empty?
          borrower = @plan.construction_root_slot(instruction.logical_object_id)
          return false unless lend([borrower], index, sources, busy, loans)
        end
      end
      true
    end

    # Before packing, surviving allocation ranks are dense in publication
    # order. A gap between dropped ranks belongs to a different live root.
    private def rank(slot : Int32) : Int32?
      if projection = @projection
        projection[slot]
      else
        slot
      end
    end

    # Commit the entire range only after finding a run on every arm. A
    # miss leaves it static. A failed charge discards the whole schedule.
    private def lend(members, index, sources, busy, loans) : Bool
      sources.reverse_each do |id|
        return false unless charge
        starts = {} of Int32 => Int32
        arms = @branches[id]
        arms.each do |selector, drops|
          return false unless charge
          break if drops.size < members.size
          start = (0..(drops.size - members.size)).find do |pos|
            base = rank(drops[pos]).not_nil!
            members.each_with_index.all? do |member, offset|
              return false unless charge
              donor = drops[pos + offset]
              rank(donor) == base + offset && @last[donor] >= @last[member] &&
                (busy[{selector, donor}]? || -1) < index
            end
          end
          break unless start
          starts[selector] = start
        end
        next unless starts.size == arms.size
        members.each_with_index do |member, offset|
          donors = {} of Int32 => Int32
          starts.each do |selector, start|
            donor = arms[selector][start + offset]
            busy[{selector, donor}] = @last[member]
            donors[selector] = donor
          end
          loans[member] = NativeInstanceRootLoan.new(id, donors)
        end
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
      return false if count > @remaining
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
      argument = nil
      call.argument_count.times do |i|
        value = call.argument_at(i)
        next unless value.is_a?(ProjectNativeInstanceReference)
        slots = origin(value) || return false
        return false unless touch(slots, index)
        argument = slots if i == 0
        return false unless first || ir.reference_tail || ir.forwarded_reference_formal
      end

      if first
        ir.allocation_count.times { |offset| @last[first + offset] = index }
        # Scalar-returning methods only link fresh objects inside this call.
        return true unless ir.method.result_type.kind.reference?
        return factory(call, first)
      elsif tail = ir.reference_tail
        return false if tail.call
        if store = tail.store
          return false unless argument && write_field(receiver, store.field.index, argument, index)
        end
      elsif formal = ir.forwarded_reference_formal
        @results[call.result_id] = formal.value_id == 0 ? receiver : (argument || return false)
      elsif read = ir.reference_getter_read
        # Snapshot the identity now. Re-reading the field at a later SSA
        # use would follow a replacement instead of the saved reference.
        target = read_field(receiver, read.field.not_nil!.index) || return false
        @results[call.result_id] = target
        return false unless touch(target, index)
      elsif ir.method.result_type.kind.reference?
        return false
      end
      true
    end

    # The sealed arms name fresh allocations in this invocation. Internal
    # branch IDs are representatives only. Follow every leaf, even when
    # several tests use the same parameter or name the same allocation.
    private def alternatives(choice : ProjectNativeInstanceIRReferenceChoice, values : Hash(Int32, Targets)) : Targets?
      slots = Set(Int32).new
      choice.each_guard do |guard|
        return unless charge
        unless guard.then_choice
          slots << (values[guard.then_id]?.as?(Int32) || return)
        end
        unless guard.else_choice
          slots << (values[guard.else_id]?.as?(Int32) || return)
        end
      end
      compact(slots) unless slots.empty?
    end

    # Map the method's sealed SSA namespace into this invocation's logical
    # range. All intermediate targets are protected until the call returns.
    private def factory(call : ProjectNativeInstanceInvocation, first : Int32) : Bool
      ir = call.method_ir
      values = {} of Int32 => Targets
      call.argument_count.times do |i|
        arg = call.argument_at(i)
        if arg.is_a?(ProjectNativeInstanceReference)
          values[i + 1] = origin(arg) || return false
        end
      end
      ordinal = 0
      ir.operations.each do |op|
        case op.kind
        when .allocate?
          values[op.result_id.not_nil!] = first + ordinal
          ordinal += 1
        when .initialize_field?
          field = op.field.not_nil!
          next unless field.value_type.kind.reference?
          owner = values[op.receiver_id.not_nil!]?.as?(Int32) || return false
          return false unless (first...(first + ordinal)).includes?(owner)
          target = values[op.left_id.not_nil!]? || return false
          (@fields[owner] ||= {} of Int32 => Targets)[field.index] = target
        when .call_int32?
          nested = op.scalar_call.not_nil!
          next unless id = nested.reference_id
          store = nested.target.local_reference_setter || return false
          owner = values[op.receiver_id.not_nil!]?.as?(Int32) || return false
          return false unless (first...(first + ordinal)).includes?(owner)
          target = if choice = nested.choice
                     alternatives(choice, values) || return false
                   else
                     values[id]? || return false
                   end
          fields = @fields[owner]? || return false
          fields[store.field.index] = target
        when .return_value?
          if choice = op.return_choice
            origins = alternatives(choice, values) || return false
            @results[call.result_id] = origins
            if @plan.runtime_facts.releases_unselected_roots? && origins.is_a?(Set(Int32))
              return false unless plan_branches(call, first, origins)
            end
          else
            result = @plan.invocation_result_root_slot(call.result_id) || return false
            return false unless values[op.left_id.not_nil!]? == result
            @results[call.result_id] = result
          end
        else
          return false
        end
      end
      true
    end

    # Take the snapshot here, before later setters in main can sever an
    # edge. Only the selected fresh result escapes this sealed invocation.
    # All stores have fresh receivers, so older arguments cannot lead back.
    private def plan_branches(call : ProjectNativeInstanceInvocation, first : Int32, origins : Set(Int32)) : Bool
      count = call.method_ir.allocation_count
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
    private def propagate(size : Int32) : Hash(Int32, Array(Int32))?
      seeds = {} of Int32 => Array(Int32)
      @last.each_with_index do |index, slot|
        return if index < 0
        (seeds[index] ||= [] of Int32) << slot
      end
      (size - 1).downto(0) do |index|
        next unless pending = seeds[index]?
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
            return unless complete
          end
        end
      end
      releases = {} of Int32 => Array(Int32)
      @last.each_with_index { |index, slot| (releases[index] ||= [] of Int32) << slot }
      releases
    end
  end
end
