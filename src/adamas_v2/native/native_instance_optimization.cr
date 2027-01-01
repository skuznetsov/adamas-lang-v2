require "./project_native_instance_placement_analysis"
require "./native_instance_root_lifetime"
require "./native_instance_root_reuse"
require "../semantic/project_native_instance_reference_flow"
require "../semantic/project_native_instance_choice_flow"

module AdamasV2
  enum NativeInstanceOptimizationMode
    Direct
    EmptySchedule
    ForwardLocalFields
    ElideLocalStores
    ScalarReplaceLocalFields
    ElideLocalOwnership

    def field_forwarding_enabled? : Bool
      forward_local_fields? || elide_local_stores? || scalar_replace_local_fields?
    end

    # The direct builds keep every check, so they can expose a wrong proof.
    def removes_proven_checks? : Bool
      !direct? && !empty_schedule?
    end
  end

  alias NativeInstanceFieldSource = ProjectNativeInstanceIROperation | NativeInstanceFieldWrite | NativeInstanceFieldMerge | NativeInstanceFieldExit
  alias NativeInstanceRequiredStores = Set(Tuple(ProjectNativeInstanceIROperation, ProjectNativeInstanceIROperation))
  alias NativeInstanceLiveMerges = Hash(Tuple(ProjectNativeInstanceIROperation, ProjectNativeInstanceIROperation), Array(NativeInstanceFieldMerge))

  # Two calls can share every operation of the same catalogued method.
  # Only the exact invocation identifies the value computed by a store.
  class NativeInstanceFieldWrite
    getter call : ProjectNativeInstanceIROperation
    getter write : ProjectNativeInstanceIROperation

    protected def initialize(@call, @write)
    end
  end

  # The value of a field after a call that can write it through a stack image.
  class NativeInstanceFieldExit
    getter call : ProjectNativeInstanceIROperation
    getter field : ProjectNativeInstanceField

    protected def initialize(@call, @field)
    end
  end

  # A method with a loop, a call on `self` or a Bool field is not repeated in
  # its caller. It runs as a function, and its virtual receiver has an image in
  # the frame of the caller. The image gets every field that the method can
  # read or write before the call, and it has no meaning after the call.
  class NativeInstanceImageCall
    getter entries : Hash(ProjectNativeInstanceField, NativeInstanceFieldSource)
    getter exits : Array(ProjectNativeInstanceField)

    protected def initialize(@entries, @exits)
    end
  end

  # Only a direct initializer can identify a caller formal in a leaf guard.
  record NativeInstanceFieldGuard, parameter_id : Int32, threshold : Int32

  # A merge belongs to one call, field and join. Its inputs are definitions,
  # not expressions to compute eagerly in the predecessor or the join.
  class NativeInstanceFieldMerge
    getter call : ProjectNativeInstanceIROperation
    getter join : ProjectNativeInstanceIROperation
    getter field : ProjectNativeInstanceField
    getter then_source : NativeInstanceFieldSource
    getter else_source : NativeInstanceFieldSource
    getter guard : NativeInstanceFieldGuard?

    protected def initialize(@call, @join, @field, @then_source, @else_source, @guard)
    end
  end

  # A definition includes its allocation and exact initializer, call-site
  # write or phi. Two equal Int32 values need not have the same provenance.
  record NativeInstanceFieldDefinition, receiver_id : Int32, source : NativeInstanceFieldSource

  # A pending subtree covers adjacent signed intervals on one formal.
  # Its outermost inputs are enough to check the next cut in constant time.
  class NativeInstanceRangeSelect(T)
    MAX_CUTS = ProjectNativeInstanceLinkStates::MAX_INDEPENDENT_STATES - 1

    getter guard : ProjectNativeInstanceIRReferenceChoice
    getter cuts : Int32
    getter highest : T
    getter lowest : T

    private def initialize(@guard, @high : self | T, @low : self | T, @cuts, @redundant_cut : Bool)
      high, low = @high, @low
      @highest = high.is_a?(self) ? high.highest : high
      @lowest = low.is_a?(self) ? low.lowest : low
    end

    def self.join(guard, high : self | T, low : self | T, & : self -> T) : self | T
      # A different axis or a full window ends the proof. Keep the computed
      # operand, with no range facts crossing that boundary.
      if high.is_a?(self) && (high.guard.parameter_id != guard.parameter_id || high.guard.threshold <= guard.threshold)
        high = yield high
      end
      if low.is_a?(self) && (low.guard.parameter_id != guard.parameter_id || low.guard.threshold >= guard.threshold)
        low = yield low
      end
      cuts = 1 + (high.is_a?(self) ? high.cuts : 0) + (low.is_a?(self) ? low.cuts : 0)
      if cuts > MAX_CUTS
        high = yield high if high.is_a?(self)
        low = yield low if low.is_a?(self)
        cuts = 1
      end

      above = high.is_a?(self) ? high.lowest : high
      below = low.is_a?(self) ? low.highest : low
      redundant = above == below
      if redundant
        return high unless low.is_a?(self)
        return low unless high.is_a?(self)
      end
      new(guard, high, low, cuts, redundant)
    end

    # At a redundant cut, extend the lower subtree to cover the lowest
    # interval of the upper one. Pass its result only down that low edge.
    # Every pending node is consumed once, including across several joins.
    def materialize(final : Bool = false, tail : T? = nil, &emit : ProjectNativeInstanceIRReferenceChoice, T, T, Bool -> T) : T
      high, low = @high, @low
      if @redundant_cut
        suffix = low.as(self).materialize(false, tail, &emit)
        return high.as(self).materialize(final, suffix, &emit)
      end
      yes = high.is_a?(self) ? high.materialize(false, nil, &emit) : high
      no = low.is_a?(self) ? low.materialize(false, tail, &emit) : (tail.nil? ? low : tail)
      emit.call(@guard, yes, no, final)
    end
  end

  # An index names an earlier select in this read's postorder schedule.
  alias NativeInstanceFieldInput = NativeInstanceFieldDefinition | Int32

  record NativeInstanceFieldSelect,
    guard : ProjectNativeInstanceIRReferenceChoice,
    high : NativeInstanceFieldInput,
    low : NativeInstanceFieldInput do
    def self.build(links : ProjectNativeInstanceLinkStates, definitions : Array(NativeInstanceFieldDefinition)) : Array(self)
      selects = [] of self
      if links.multi_input?
        # Indices in this table belong to one complete projection.
        seen = {} of Tuple(Int32, Int32, NativeInstanceFieldInput, NativeInstanceFieldInput) => Int32
        root = project(links.root, definitions, selects, seen)
        intern(root, selects, seen) if root.is_a?(Pending)
      else
        previous = result = definitions.first
        links.each_interval_cut do |index, guard|
          current = definitions[index]
          next if current == previous
          selects << new(guard, result, current)
          result = selects.size - 1
          previous = current
        end
      end
      selects
    end

    private alias Pending = NativeInstanceRangeSelect(NativeInstanceFieldInput)

    # Only visit the authenticated selector (at most 32 leaf occurrences).
    private def self.project(node, definitions, selects, seen) : Pending | NativeInstanceFieldInput
      return definitions[node] if node.is_a?(Int32)
      high = project(node.high, definitions, selects, seen)
      low = project(node.low, definitions, selects, seen)
      Pending.join(node.guard, high, low) { |child| intern(child, selects, seen) }
    end

    private def self.intern(child : Pending, selects, seen) : Int32
      child.materialize do |guard, high, low, _|
        seen[{guard.parameter_id, guard.threshold, high, low}] ||= begin
          selects << new(guard, high, low)
          selects.size - 1
        end
      end.as(Int32)
    end
  end

  # A reference to the final scalar select of a dominating read. Keep no
  # pointer to its proof table or to any earlier substitution chain.
  record NativeInstanceSelectedScalar, producer : ProjectNativeInstanceIROperation, index : Int32

  # A pure projected read has one scalar input before its checked add.
  # Share the schedule and the dominating input, never the add's result.
  class NativeInstanceFieldProjection
    getter producer : ProjectNativeInstanceIROperation
    @reuse : Hash(Int32, NativeInstanceSelectedScalar)?
    @live : UInt32 = 0

    def initialize(@producer, links : ProjectNativeInstanceLinkStates, definitions : Array(NativeInstanceFieldDefinition))
      @choices = NativeInstanceFieldSelect.build(links, definitions)
    end

    protected def initialize(@producer, @choices : Array(NativeInstanceFieldSelect), @reuse, @live)
    end

    def [](index : Int32) : NativeInstanceFieldSelect
      @choices[index]
    end

    def reuse(index : Int32) : NativeInstanceSelectedScalar?
      @reuse.try(&.[index]?)
    end

    def selections : Array(NativeInstanceFieldSelect)
      @choices.dup
    end

    def each_selection(& : NativeInstanceFieldSelect, Int32 ->) : Nil
      @choices.each_with_index do |choice, index|
        yield choice, index if !@reuse || @live.bit(index) == 1
      end
    end

    def size : Int32
      @choices.size
    end
  end

  class NativeInstanceForwardedField
    # The scalar receiver can differ from the holder of a projected link.
    getter receiver_id : Int32
    getter leaf : ProjectNativeInstanceMethodIR

    def selection_origin : ProjectNativeInstanceIROperation?
      return unless projection = @projection
      projection.producer unless projection.producer.same?(@call)
    end

    def selection_reuse(index : Int32) : NativeInstanceSelectedScalar?
      @projection.try(&.reuse(index))
    end

    def last_selection_index : Int32
      @projection.not_nil!.size - 1
    end

    def selections : Array(NativeInstanceFieldSelect)
      @projection.try(&.selections) || [] of NativeInstanceFieldSelect
    end

    def each_selection(& : NativeInstanceFieldSelect, Int32 ->) : Nil
      @projection.try(&.each_selection { |choice, index| yield choice, index })
    end

    protected def initialize(
      @call : ProjectNativeInstanceIROperation,
      @receiver_id : Int32,
      @leaf : ProjectNativeInstanceMethodIR,
      @sources : Hash(ProjectNativeInstanceIROperation, NativeInstanceFieldSource),
      @merges : NativeInstanceLiveMerges,
      @required_stores : NativeInstanceRequiredStores?,
      @projection : NativeInstanceFieldProjection? = nil,
    )
      # A later read can make an earlier call's merge live. Record it at
      # its producer, including nested merges needed only by another phi.
      pending = @sources.values
      each_selection do |choice, _|
        {choice.high, choice.low}.each do |input|
          pending << input.source if input.is_a?(NativeInstanceFieldDefinition)
        end
      end
      self.class.register_sources(pending, @merges)
    end

    def self.register_sources(pending : Array(NativeInstanceFieldSource), merges : NativeInstanceLiveMerges) : Nil
      while source = pending.pop?
        next unless source.is_a?(NativeInstanceFieldMerge)
        at_join = merges[{source.call, source.join}] ||= [] of NativeInstanceFieldMerge
        next if at_join.includes?(source)
        at_join << source
        pending << source.then_source << source.else_source
      end
    end

    def source_for(read : ProjectNativeInstanceIROperation) : NativeInstanceFieldSource
      @sources[read]
    end

    def with_projection(projection : NativeInstanceFieldProjection) : self
      self.class.new(@call, @receiver_id, @leaf, @sources, @merges, @required_stores, projection)
    end

    def store_required?(write : ProjectNativeInstanceIROperation) : Bool
      if required = @required_stores
        required.includes?({@call, write})
      else
        true
      end
    end

    def merges_at(join : ProjectNativeInstanceIROperation) : Array(NativeInstanceFieldMerge)
      @merges[{@call, join}]?.try(&.dup) || [] of NativeInstanceFieldMerge
    end
  end

  struct NativeInstanceFieldMaterialization
    getter receiver_id : Int32
    getter field : ProjectNativeInstanceField
    getter source : NativeInstanceFieldSource

    def initialize(@receiver_id, @field, @source)
    end
  end

  class NativeInstanceOptimizationResult
    getter forwards : Hash(ProjectNativeInstanceIROperation, NativeInstanceForwardedField)
    getter image_calls : Hash(ProjectNativeInstanceIROperation, NativeInstanceImageCall)

    getter physical_root_count : Int32
    @physical_slots : Array(Int32?)?
    @root_schedule : NativeInstanceRootSchedule?
    # Keep selectors, borrowers and donors logical until address emission.
    private alias Borrowers = Hash(Int32, Hash(Int32, Int32))
    @loans_by_call = {} of Int32 => Borrowers
    @partial : Hash(ProjectNativeInstanceMethodIR, Set(Int32))

    protected def initialize(
      plan : ProjectNativeInstanceEmissionPlan,
      @forwards,
      @external_receivers : Hash(ProjectNativeInstanceIROperation, Int32)?,
      @scalarized : Set(ProjectNativeInstanceMethodIR)?,
      @materializations : Hash(ProjectNativeInstanceIROperation, Array(NativeInstanceFieldMaterialization))?,
      @virtualized : Set(ProjectNativeInstanceMethodIR)? = nil,
      @partial = {} of ProjectNativeInstanceMethodIR => Set(Int32),
      @image_calls = {} of ProjectNativeInstanceIROperation => NativeInstanceImageCall,
      *,
      max_choice_visits : Int32 = NativeInstanceGraphLifetime::MAX_CHOICE_VISITS,
    )
      @physical_root_count = plan.root_slot_count
      project_virtual_roots(plan)
      projection = @physical_slots if plan.runtime_facts.reuses_factory_roots?
      @root_schedule = schedule = NativeInstanceRootLifetime.analyze(plan, projection: projection, partial: @partial, max_choice_visits: max_choice_visits)
      return unless schedule && plan.runtime_facts.reuses_root_slots?
      return if plan.program.joined_thread || plan.program.foreign_retention

      # Keep logical identities through retirement. Every emitter consumer,
      # including dynamic slot comparisons, sees the same final projection.
      slots = @physical_slots ||= Array(Int32?).new(@physical_root_count) { |i| i }
      count = @physical_root_count
      @physical_root_count = NativeInstanceRootReuse.pack(plan, slots, count, schedule.releases)
      return if schedule.loans.empty?

      # Test the full candidate against the static layout. Removing a
      # reservation can change fragmentation of later contiguous ranges.
      trial = slots.dup
      schedule.loans.each_key { |borrower| trial[borrower] = nil }
      capacity = NativeInstanceRootReuse.pack(plan, trial, count, schedule.releases)
      return unless capacity < @physical_root_count
      return unless valid_root_loans?(plan, slots, trial, schedule)
      @physical_slots = trial
      @physical_root_count = capacity
      schedule.loans.each do |borrower, loan|
        (@loans_by_call[loan.result_id] ||= Borrowers.new)[borrower] = loan.donors
      end
    end

    private record Lender, positions : Hash(Int32, Int32), drops : Hash(Int32, Set(Int32))

    # Check the final layout in program order. Once every incoming arm
    # proves base + offset, the offsets alone suffice for the next call.
    # No ancestor choices or paths are copied into a descendant's proof.
    private def valid_root_loans?(plan, original, trial, schedule) : Bool
      loans = schedule.loans
      lenders = {} of Int32 => Lender
      plan.program.instructions.each do |instruction|
        case instruction
        when ProjectNativeInstanceConstructInstruction
          slot = plan.construction_root_slot(instruction.logical_object_id)
          next unless loans.has_key?(slot)
          return false unless valid_borrowed_run?([slot], loans, lenders)
        when ProjectNativeInstanceInvocation
          id = instruction.result_id
          first = plan.invocation_root_slot(id) || next
          members = (first...(first + instruction.method_ir.root_slot_count)).select { |slot| original[slot] }
          borrowed = members.any? { |slot| loans.has_key?(slot) }
          if borrowed
            return false unless valid_borrowed_run?(members, loans, lenders)
            next unless plan.runtime_facts.relends_factory_roots?
          end
          arms = schedule.branch_releases[id]? || next
          positions = {} of Int32 => Int32
          members.each_with_index do |slot, offset|
            positions[slot] = borrowed ? offset : (trial[slot] || return false)
          end
          lenders[id] = Lender.new(positions, arms.transform_values(&.to_set))
        end
      end
      true
    end

    private def valid_borrowed_run?(members, loans, lenders) : Bool
      base = loans[members.first]? || return false
      source = lenders[base.result_id]? || return false
      return false unless base.donors.size == source.drops.size && !base.donors.empty?
      members.each_with_index do |member, offset|
        loan = loans[member]? || return false
        return false unless loan.result_id == base.result_id && loan.donors.size == base.donors.size
        base.donors.each do |selector, start|
          return false unless source.positions.has_key?(selector)
          donor = loan.donors[selector]? || return false
          return false unless source.drops[selector]?.try(&.includes?(donor))
          position = source.positions[start]? || return false
          return false unless source.positions[donor]? == position + offset
        end
      end
      true
    end

    def borrowed_roots(result_id : Int32) : Borrowers?
      @loans_by_call[result_id]?
    end

    def borrowed_root?(logical : Int32) : Bool
      !@loans_by_call.empty? && !!@root_schedule.try(&.loans.has_key?(logical))
    end

    def each_released_logical_root(index : Int32, &) : Nil
      return unless logical = @root_schedule.try { |schedule| schedule.releases[index]? }
      logical.each { |original| yield original }
    end

    # Project all address guards before emitting any stores. A virtual
    # member needs no clear. An unprojectable selector invalidates the call.
    def logical_branch_releases(result_id : Int32) : NativeInstanceRootSchedule::Releases?
      arms = @root_schedule.try { |schedule| schedule.branch_releases[result_id]? } || return
      projected = NativeInstanceRootSchedule::Releases.new
      arms.each do |origin, drops|
        return unless borrowed_root?(origin) || projected_root_slot(origin)
        slots = drops.select { |slot| borrowed_root?(slot) || projected_root_slot(slot) }
        projected[origin] = slots unless slots.empty?
      end
      projected unless projected.empty?
    end

    private def project_virtual_roots(plan : ProjectNativeInstanceEmissionPlan) : Nil
      return if (@virtualized.nil? || @virtualized.not_nil!.empty?) && @partial.empty?

      # Retire exactly the proven virtual sites. Survivors keep allocation order.
      slots = Array(Int32?).new(@physical_root_count) { |i| i }
      plan.program.invocations.each do |call|
        next unless @virtualized.try(&.includes?(call.method_ir)) || @partial.has_key?(call.method_ir)
        first = plan.invocation_root_slot(call.result_id).not_nil!
        if @virtualized.try(&.includes?(call.method_ir))
          call.method_ir.allocation_count.times { |i| slots[first + i] = nil }
        elsif ids = @partial[call.method_ir]?
          call.method_ir.allocations.each_with_index do |allocation, i|
            slots[first + i] = nil if ids.includes?(allocation.result_id.not_nil!)
          end
        end
      end
      @physical_root_count = 0
      slots.each_index do |i|
        next if slots[i].nil?
        slots[i] = @physical_root_count
        @physical_root_count += 1
      end
      @physical_slots = slots
    end

    def virtualized?(ir : ProjectNativeInstanceMethodIR) : Bool
      @virtualized.try(&.includes?(ir)) || false
    end

    def virtual_allocation?(ir : ProjectNativeInstanceMethodIR, id : Int32) : Bool
      virtualized?(ir) || (@partial[ir]?.try(&.includes?(id)) || false)
    end

    def physical_allocation_count(ir : ProjectNativeInstanceMethodIR) : Int32
      return 0 if virtualized?(ir)
      ir.allocation_count - (@partial[ir]?.try(&.size) || 0)
    end

    def physical_root_slot(original : Int32) : Int32
      raise IndexError.new if original < 0
      if slots = @physical_slots
        slots[original] || raise ArgumentError.new("virtual local has no physical root")
      else
        raise IndexError.new if original >= @physical_root_count
        original
      end
    end

    # A choice proof may mention a source allocation removed by scalar
    # replacement. Such a proof cannot authorize a physical root load.
    def projected_root_slot(original : Int32) : Int32?
      return if original < 0
      if slots = @physical_slots
        slots[original]?
      elsif original < @physical_root_count
        original
      end
    end

    # The first surviving logical root may have a runtime address.
    def invocation_root_base(plan : ProjectNativeInstanceEmissionPlan, call : ProjectNativeInstanceInvocation) : Int32?
      first = plan.invocation_root_slot(call.result_id) || return
      return first unless @physical_slots
      (first...(first + call.method_ir.allocation_count)).find do |original|
        borrowed_root?(original) || projected_root_slot(original)
      end
    end

    def invocation_physical_root_slot(plan : ProjectNativeInstanceEmissionPlan, call : ProjectNativeInstanceInvocation) : Int32?
      invocation_root_base(plan, call).try { |slot| projected_root_slot(slot) }
    end

    def external_receiver(op : ProjectNativeInstanceIROperation) : Int32?
      @external_receivers.try(&.[op]?)
    end

    def scalarized?(ir : ProjectNativeInstanceMethodIR) : Bool
      @scalarized.try(&.includes?(ir)) || false
    end

    def materializations_before(op : ProjectNativeInstanceIROperation) : Array(NativeInstanceFieldMaterialization)
      @materializations.try(&.[op]?).try(&.dup) || [] of NativeInstanceFieldMaterialization
    end
  end

  # Local aliases share the allocation identified by their receiver SSA ID.
  # Substitutions are keyed by caller operation.
  module NativeInstanceOptimizationSchedule
    private alias FieldState = Hash(ProjectNativeInstanceField, NativeInstanceFieldSource)

    private def self.forward_references?(plan : ProjectNativeInstanceEmissionPlan, mode : NativeInstanceOptimizationMode) : Bool
      mode.field_forwarding_enabled? && !plan.program.joined_thread && !plan.program.foreign_retention
    end

    # The sealed IR identifies the returned formal, including when the actual
    # receiver and argument alias. Do not infer forwarding from a method name.
    def self.forwarded_formal(plan : ProjectNativeInstanceEmissionPlan, mode : NativeInstanceOptimizationMode, call : ProjectNativeInstanceInvocation) : ProjectNativeInstanceIRFormal?
      return unless forward_references?(plan, mode)
      return unless formal = call.method_ir.forwarded_reference_formal
      return if call.counter || call.argument_count != 1 || plan.invocation_root_slot(call.result_id)
      formal if call.argument.is_a?(ProjectNativeInstanceReference)
    end

    # Only replace a pure getter. Bind the exact allocation to its live root
    # as the producer executes. The emission plan owns the physical slots.
    def self.reference_forwards(plan : ProjectNativeInstanceEmissionPlan, mode : NativeInstanceOptimizationMode, *, max_transfers : Int32 = 64) : Hash(ProjectNativeInstanceInvocation, ProjectNativeInstanceReference)
      raise ArgumentError.new("reference transfer budget must be nonnegative") if max_transfers < 0
      forwards = {} of ProjectNativeInstanceInvocation => ProjectNativeInstanceReference
      return forwards unless forward_references?(plan, mode)
      program = plan.program
      flow = nil
      available = {} of ProjectNativeInstanceReferenceAllocation => ProjectNativeInstanceReference
      returned = program.returned_allocations.to_h { |allocation| {allocation.invocation, allocation} }
      program.instructions.each do |instruction|
        if instruction.is_a?(ProjectNativeInstanceConstructInstruction)
          available[instruction] = ProjectNativeInstanceRootRef.new(instruction.logical_object_id)
          next
        end
        next unless call = instruction.as?(ProjectNativeInstanceInvocation)
        if allocation = returned[call]?
          if plan.invocation_result_root_slot(call.result_id)
            available[allocation] = ProjectNativeInstanceResultRef.new(call.result_id)
          end
          next
        end
        next unless call.direct_reference_getter?
        next if plan.invocation_root_slot(call.result_id)
        flow ||= ProjectNativeInstanceReferenceFlow.new(program)
        origin = flow.origin_of_result(call, max_transfers: max_transfers)
        next unless (allocation = origin.allocation) && origin.unknown_reason.nil?
        if reference = available[allocation]?
          forwards[call] = reference
        end
      end
      forwards
    end

    # Count whole paths, including repeated visits to a shared child.
    # Unary nodes consume work even when they add no terminal paths.
    class ChoiceBudget
      @nodes = 16
      @targets = 8

      def node? : Bool
        (@nodes -= 1) >= 0
      end

      def target? : Bool
        (@targets -= 1) >= 0
      end
    end

    private def self.valid_choice?(
      origin : ProjectNativeInstanceChoiceOrigin,
      plan : ProjectNativeInstanceEmissionPlan,
      calls : Hash(Int32, ProjectNativeInstanceInvocation),
      constructions : Set(Int32),
      budget : ChoiceBudget,
    ) : Bool
      producer = origin.producer
      return false unless calls[producer.result_id]?.try(&.same?(producer))
      return false unless producer.method_ir.return_choice && plan.invocation_root_slot(producer.result_id)
      return false if origin.targets.empty? || !budget.node?
      origin.targets.all? do |ordinal, target|
        next false unless ordinal >= 0 && ordinal < producer.method_ir.allocation_count
        if target.is_a?(ProjectNativeInstanceChoiceOrigin)
          valid_choice?(target, plan, calls, constructions, budget)
        else
          next false unless budget.target?
          case target
          when Int32
            target >= 0 && target < producer.method_ir.allocation_count
          when ProjectNativeInstanceRootRef
            constructions.includes?(target.slot)
          when ProjectNativeInstanceResultRef
            calls.has_key?(target.value_id) && !plan.invocation_result_root_slot(target.value_id).nil?
          else
            false
          end
        end
      end
    end

    # Keep the dynamic proof separate from the single-allocation schedule.
    # Physical slot projection is checked by the emitter after scalarization.
    def self.choice_forwards(plan : ProjectNativeInstanceEmissionPlan, mode : NativeInstanceOptimizationMode, *, max_transfers : Int32 = 64) : Hash(ProjectNativeInstanceInvocation, ProjectNativeInstanceChoiceOrigin)
      raise ArgumentError.new("choice transfer budget must be nonnegative") if max_transfers < 0
      forwards = {} of ProjectNativeInstanceInvocation => ProjectNativeInstanceChoiceOrigin
      return forwards unless forward_references?(plan, mode)
      return forwards unless max_transfers > 0 && plan.method_irs.any?(&.return_choice)
      flow = ProjectNativeInstanceChoiceFlow.new(plan.program, max_transfers)
      constructions = Set(Int32).new
      calls = {} of Int32 => ProjectNativeInstanceInvocation
      plan.program.instructions.each do |instruction|
        if instruction.is_a?(ProjectNativeInstanceConstructInstruction)
          constructions << instruction.logical_object_id
          next
        end
        next unless call = instruction.as?(ProjectNativeInstanceInvocation)
        if call.direct_reference_getter? && !plan.invocation_root_slot(call.result_id)
          if origin = flow.origin_of_result(call)
            valid = valid_choice?(origin, plan, calls, constructions, ChoiceBudget.new)
            forwards[call] = origin if valid
          end
        end
        calls[call.result_id] = call
      end
      forwards
    end

    # A scalarized caller needs both the substitutions and their writebacks.
    # Never publish a substitutions-only schedule for this mode.
    def self.run(
      plan : ProjectNativeInstanceEmissionPlan,
      mode : NativeInstanceOptimizationMode,
      *,
      max_escape_operations : Int32? = nil,
      max_field_operations : Int32? = nil,
      max_choice_visits : Int32 = NativeInstanceGraphLifetime::MAX_CHOICE_VISITS,
    ) : NativeInstanceOptimizationResult
      forwards = {} of ProjectNativeInstanceIROperation => NativeInstanceForwardedField
      image_calls = {} of ProjectNativeInstanceIROperation => NativeInstanceImageCall
      partial = {} of ProjectNativeInstanceMethodIR => Set(Int32)
      scalarized = Set(ProjectNativeInstanceMethodIR).new if mode.scalar_replace_local_fields?
      materializations = {} of ProjectNativeInstanceIROperation => Array(NativeInstanceFieldMaterialization) if mode.scalar_replace_local_fields?
      external_receivers = {} of ProjectNativeInstanceIROperation => Int32 if mode.scalar_replace_local_fields?
      unless mode.field_forwarding_enabled?
        return NativeInstanceOptimizationResult.new(plan, forwards, external_receivers, scalarized, materializations,
          max_choice_visits: max_choice_visits)
      end

      if mode.scalar_replace_local_fields? && plan.runtime_facts.permits_virtual_scalar_locals?
        virtualized = Set(ProjectNativeInstanceMethodIR).new
        calls_by_method = plan.program.invocations.group_by(&.method_ir.method)
      end

      assessments = ProjectNativeInstancePlacementAnalysis.query(
        plan,
        max_escape_operations: max_escape_operations,
        max_field_operations: max_field_operations,
      ).to_h { |entry| {entry.escape.scope, entry} }

      plan.method_irs.each do |ir|
        assessment = assessments[ir.method.declaration]?
        next unless assessment && assessment.observability_blocker.nil? && assessment.field_effects.coverage_gap.nil?
        allocation = ir.allocation
        next unless allocation && !ir.reference_tail && assessment.escapes.size == ir.allocation_count
        if ir.returned_local_allocation || ir.return_choice
          next unless mode.scalar_replace_local_fields? && plan.runtime_facts.permits_partial_graph_locals? && ir.allocation_count > 1
          ids = Set(Int32).new
        else
          ids = nil
        end
        next unless ir.allocations.each_with_index.all? do |object, index|
                      fact = assessment.escapes[index]
                      next false unless fact.unknown_reason.nil? && fact.scope == ir.method.declaration && fact.allocation == object.source
                      if fact.escape.no_escape?
                        ids.try(&.add(object.result_id.not_nil!))
                        true
                      else
                        !ids.nil? && fact.escape.escapes_to_caller?
                      end
                    end
        next if ids && ids.empty?
        # Each site has the scalar fields of its own class.
        scalar_counts = {} of Int32 => Int32
        only_scalars = true
        known_carriers = true
        ir.each_allocation do |site, klass|
          fields = klass.fields
          count = fields.count(&.value_type.scalar?)
          scalar_counts[site.result_id.not_nil!] = count
          only_scalars = false if count != fields.size
          known_carriers = false unless fields.all? { |field| field.value_type.scalar? || field.value_type.kind.reference? }
        end
        next if !only_scalars && !mode.scalar_replace_local_fields?
        # One emitted method has one calling convention. Every invocation
        # must use this exact IR before we can drop its caller-owned roots.
        calls = calls_by_method.try(&.[ir.method]?)
        # The emitter resolves nested calls to the catalog body, which is this
        # IR, even if a caller holds a separate lowering of the method.
        all_calls = !calls_by_method.nil? && (calls.nil? || calls.all? { |call| call.method_ir.same?(ir) })
        graph = plan.runtime_facts.permits_virtual_graph_locals? && !only_scalars && known_carriers &&
                closed_local_links?(ir, ids)
        next if ids && !(graph && all_calls)
        virtual = (only_scalars || graph) && ir.method.result_type.kind.int32? && all_calls
        tracker = FieldTracker.new(allocation, assessment.field_effects.field_accesses, mode, virtual, ids)
        chain = tracker.track(plan, ir, scalar_counts)
        complete = (virtual || !ids.nil?) && chain && ir.operations.all? do |op|
          !op.kind.call_int32? || (graph && op.scalar_call.try(&.reference_id)) || chain.has_key?(op) || tracker.image_calls.has_key?(op)
        end
        if ids
          next unless complete && tracker.external_receivers.empty?
          partial[ir] = ids
        elsif virtual && graph && (!complete || !tracker.external_receivers.empty?)
          # A failed graph proof must retain the physical writeback schedule.
          virtual = false
          # Retrying physical placement must not replenish the method's visit budget.
          tracker = FieldTracker.new(allocation, assessment.field_effects.field_accesses, mode, false,
            equivalence: tracker.equivalence)
          chain = tracker.track(plan, ir, scalar_counts)
        end
        if chain
          if virtual
            next unless complete
            virtualized.not_nil! << ir
          end
          forwards.merge!(chain)
          image_calls.merge!(tracker.image_calls)
          if scalarized && materializations && external_receivers
            external_receivers.merge!(tracker.external_receivers)
            scalarized << ir
            materializations.merge!(tracker.materializations.not_nil!)
          end
        end
      end
      NativeInstanceOptimizationResult.new(plan, forwards, external_receivers, scalarized, materializations, virtualized, partial, image_calls,
        max_choice_visits: max_choice_visits)
    end

    # Check every strong store at its original point, including overwritten and
    # unread edges. A formal is never a fresh allocation, even if it aliases one.
    # Independently check the escape partition. No physical store may
    # consume a virtual address, including on an unselected guard arm.
    private def self.closed_local_links?(ir : ProjectNativeInstanceMethodIR, virtual : Set(Int32)?) : Bool
      locals = Set(Int32).new
      dropped = Set(Int32).new
      ir.operations.each do |op|
        return false if (left = op.left_id) && dropped.includes?(left)
        return false if (right = op.right_id) && dropped.includes?(right)
        return false if (receiver = op.receiver_id) && dropped.includes?(receiver)
        return false if (reference = op.scalar_call.try(&.reference_id)) && dropped.includes?(reference)
        if op.kind.allocate?
          return false unless (id = op.result_id) && locals.add?(id)
        elsif op.kind.call_factory?
          # The callee can store its arguments in a physical object.
          return false
        elsif op.kind.return_value? && virtual
          # Check the publication boundary independently of escape facts.
          # A whole isolated cycle can be internally closed yet returned.
          if choice = op.return_choice
            choice.each_guard do |guard|
              return false if virtual.includes?(guard.then_id) || virtual.includes?(guard.else_id)
            end
          elsif (result = op.left_id) && virtual.includes?(result)
            return false
          end
        elsif op.kind.initialize_field? && op.field.try(&.value_type.kind.reference?)
          return false unless (receiver = op.receiver_id) && locals.includes?(receiver) &&
                              (source = op.left_id) && locals.includes?(source)
          return false if virtual && !virtual.includes?(receiver) && virtual.includes?(source)
        elsif op.kind.call_int32? && (call = op.scalar_call) && (source = call.reference_id)
          return false unless (receiver = op.receiver_id) && locals.includes?(receiver) &&
                              locals.includes?(source)
          protected_targets = virtual.try(&.includes?(receiver)) ? nil : virtual
          return false if protected_targets.try(&.includes?(source))
          if choice = call.choice
            valid = true
            choice.each_guard do |guard|
              valid = false unless locals.includes?(guard.then_id) && locals.includes?(guard.else_id) &&
                                   !dropped.includes?(guard.parameter_id)
              if protected_targets
                valid = false if protected_targets.includes?(guard.then_id) || protected_targets.includes?(guard.else_id)
              end
            end
            return false unless valid
          end
          # Setter results are literals, but dropping a used result would leave
          # its SSA definition unavailable to the rest of the method.
          id = op.result_id
          return false unless id
          dropped << id
        end
      end
      true
    end

    # A projection depends on every traversed edge and scalar leaf, including
    # those absent from the first map. The sealed trace already identifies
    # each location by allocation and field declaration, through any alias.
    private class ProjectionProof
      getter projection : NativeInstanceFieldProjection
      getter definitions : Array(NativeInstanceFieldDefinition)
      getter last_link_store : Int32
      property pending : Bool = false
      @locations = Set(Tuple(ProjectHirNodeHandle, ProjectHirNodeHandle)).new

      def initialize(@read : ProjectNativeInstanceIROperation, @projection, @definitions, @last_link_store, accesses, first, limit)
        # Each admitted read owns a disjoint slice of the budgeted trace.
        (first...limit).each do |i|
          witness = accesses[i].witness
          @locations << {witness.receiver_origin, witness.field_declaration}
        end
      end

      def depends_on?(allocation, field) : Bool
        @locations.includes?({allocation.source, field.declaration})
      end

      # Pure getters ignore their literal argument. The checked scalar add
      # still uses this call's argument, even on a hit.
      def same_path?(op) : Bool
        return false unless @read.receiver_id == op.receiver_id
        a = @read.scalar_call.not_nil!
        b = op.scalar_call.not_nil!
        return false unless a.target.method.same?(b.target.method)
        left, right = a.projection.not_nil!, b.projection.not_nil!
        left.size == right.size && left.each_with_index.all? { |step, i| step.target.method.same?(right[i].target.method) }
      end
    end

    # Compare the actual producer with a fresh read, never map or select
    # indices from different schedules. Split only on undecided signed cuts.
    # The visit budget belongs to the method, including failed comparisons.
    private class ProjectionEquivalence
      private alias Range = ProjectNativeInstanceLinkStates::GuardRange
      private alias Scope = Hash(Int32, Range)
      @ranges = Scope.new(Range.new)

      def initialize(@remaining : Int32 = ProjectNativeInstanceLinkStates::MAX_TRANSFER_VISITS)
      end

      def equivalent?(old : NativeInstanceFieldProjection, fresh : NativeInstanceFieldProjection) : Bool
        return false if @remaining.zero? || old.size.zero? || fresh.size.zero?
        return false if fresh.size >= ProjectNativeInstanceLinkStates::MAX_INDEPENDENT_STATES
        @ranges.clear
        compare(old, fresh, old.size - 1, fresh.size - 1, 0)
      end

      # Keep the full logical selection for later proofs. Only emission may
      # substitute an earlier scalar on the ranges reaching a particular arm.
      def reuse_branches(fresh, candidates, single_input) : NativeInstanceFieldProjection
        return fresh if @remaining.zero? || candidates.empty? || fresh.size < 2 ||
                        fresh.size >= ProjectNativeInstanceLinkStates::MAX_INDEPENDENT_STATES
        choices = fresh.selections
        reuse = {} of Int32 => NativeInstanceSelectedScalar
        root = choices.size - 1
        if single_input && (suffix = match_suffix(candidates, choices, root))
          reuse[root - 1] = suffix
        end

        # Reverse postorder gathers all live paths before visiting a shared
        # node. Keep each path's bounds together so gaps and correlations
        # between formals survive the join.
        return fresh if @remaining.zero?
        @remaining -= 1
        scopes = Array(Array(Scope)?).new(choices.size, nil)
        scopes[root] = [Scope.new(Range.new)]
        occurrences = 1
        live = 0_u32
        root.downto(0) do |i|
          next unless incoming = scopes[i]
          if i != root && (hit = match_branch(candidates, choices, i, incoming))
            reuse[i] = hit
            next
          end
          live |= 1_u32 << i
          choice = choices[i]
          {choice.high, choice.low}.each_with_index do |input, side|
            next unless input.is_a?(Int32)
            next if reuse.has_key?(input)
            # A binary selector with N leaf occurrences has N-1 internal
            # occurrences. Charge each one before copying its path.
            occurrences += incoming.size
            return fresh if occurrences >= ProjectNativeInstanceLinkStates::MAX_INDEPENDENT_STATES
            if @remaining < incoming.size
              @remaining = 0
              return fresh
            end
            @remaining -= incoming.size
            target = scopes[input] ||= [] of Scope
            return fresh unless propagate(target, incoming, choice.guard, side.zero?)
          end
        end
        return fresh if reuse.empty? || @remaining.zero?
        NativeInstanceFieldProjection.new(fresh.producer, choices, reuse, live)
      end

      # Only a fresh single-input schedule is a descending chain with
      # leaf lows. It already exposes every upper prefix. Rotate one cut
      # to the root to expose the longest proven lower suffix as well.
      private def match_suffix(candidates, choices, root) : NativeInstanceSelectedScalar?
        root.times do |i|
          return if @remaining.zero?
          guard = choices[i].guard
          scope = Scope.new(Range.new)
          scope[guard.parameter_id] = Range.new.branch(guard.threshold, false)
          next unless hit = match_branch(candidates, choices, root, [scope])
          pivot = choices.delete_at(i)
          # The suffix starts at the pivot's low leaf. Its shifted
          # internal indices remain local to this read's logical tree.
          choices[i] = choices[i].copy_with(high: pivot.low)
          (i + 1...root).each { |j| choices[j] = choices[j].copy_with(high: j - 1) }
          choices << pivot.copy_with(low: root - 1)
          return hit
        end
        nil
      end

      # A comparison that followed only one arm relies on the incoming
      # bounds that forced it. A split proved both arms. Decisions forced
      # by that split alone impose no constraint on another incoming path.
      private record BranchProof, initial : Scope, required : Scope do
        def record_decision(axis, cut, above) : Nil
          return unless initial[axis].decide(cut) == above
          prior = required[axis]
          required[axis] = prior.branch(cut, above) if prior.decide(cut).nil?
        end

        # Count exactly the outside slabs subtraction would create.
        # A disjoint proof returns nil. Zero means full containment.
        def residual_count(scope) : Int32?
          count = 0
          required.each do |axis, bounds|
            range = scope[axis]
            return nil if range.upper <= bounds.lower || range.lower >= bounds.upper
            count += 1 if range.lower < bounds.lower
            count += 1 if range.upper > bounds.upper
          end
          count
        end
      end

      private def match_branch(candidates, choices, index, incoming) : NativeInstanceSelectedScalar?
        # One emitted operand must agree on every path to this node.
        candidates.each do |old|
          return if @remaining.zero?
          next unless matches_all_paths?(old, choices, index, incoming)
          return NativeInstanceSelectedScalar.new(old.producer, old.size - 1)
        end
        nil
      end

      private def matches_all_paths?(old, choices, index, incoming) : Bool
        # Only paths to this exact node from this producer can share proofs.
        proven = [] of BranchProof if incoming.size > 1
        incoming.each_with_index do |scope, i|
          next if proven && covered?(proven, scope)
          return false if @remaining.zero?
          @ranges = scope.dup
          proof = BranchProof.new(scope, Scope.new(Range.new)) if i + 1 < incoming.size
          return false unless compare(old, choices, old.size - 1, index, 0, proof)
          proven << proof if proven && proof
        end
        true
      end

      private def covered?(proven, scope, candidates : UInt32? = nil, preferred = 0_u32) : Bool
        # The selector admits at most 31 internal occurrences. Each
        # saved proof belongs to an earlier occurrence of this node.
        return false if proven.size >= 32
        pending = candidates || ((1_u32 << proven.size) - 1_u32)
        partials = cheapest = 0_u32
        fewest = Int32::MAX
        until pending.zero?
          return false if @remaining.zero?
          i = (preferred.zero? ? pending : preferred).trailing_zeros_count
          bit = 1_u32 << i
          pending &= ~bit
          preferred &= ~bit
          if count = proven[i].residual_count(scope)
            if count.zero?
              @remaining -= 1
              return true
            end
            partials |= bit
            if count < fewest
              cheapest = bit
              fewest = count
            elsif count == fewest
              cheapest |= bit
            end
          end
          # Only a direct miss followed by compare can share its last
          # probe with the comparison root. Charge every residual probe.
          @remaining -= 1 if candidates || !pending.zero? || partials.popcount > 1
        end
        return false if partials.popcount < 2 || @remaining.zero?

        # Break ties by proof order. Try the other cheapest proofs
        # first on each slab, then rescore all partial matches there.
        # Even proofs preceding the pivot may be needed for coverage.
        pivot = cheapest.trailing_zeros_count
        rest = partials & ~(1_u32 << pivot)
        preferred = rest & cheapest
        core = scope.dup
        proven[pivot].required.each do |axis, bounds|
          range = core[axis]
          if range.lower < bounds.lower
            core[axis] = range.copy_with(upper: bounds.lower)
            return false unless covered?(proven, core, rest, preferred)
            range = range.copy_with(lower: bounds.lower)
          end
          if range.upper > bounds.upper
            core[axis] = range.copy_with(lower: bounds.upper)
            return false unless covered?(proven, core, rest, preferred)
            range = range.copy_with(upper: bounds.upper)
          end
          core[axis] = range
        end
        true
      end

      private def propagate(target, incoming, guard, above) : Bool
        incoming.each do |scope|
          prior = scope[guard.parameter_id]
          # Transfer prunes decided guards. Never drop an input of a live
          # select if a schedule fails that invariant.
          return false unless prior.decide(guard.threshold).nil?
          child = scope.dup
          child[guard.parameter_id] = prior.branch(guard.threshold, above)
          target << child
        end
        true
      end

      private def compare(left, right, old : NativeInstanceFieldInput, fresh : NativeInstanceFieldInput, depth : Int32, proof : BranchProof? = nil) : Bool
        return false if @remaining.zero? || depth > ProjectNativeInstanceLinkStates::MAX_TRANSFER_DEPTH
        @remaining -= 1
        if old.is_a?(Int32)
          choice = left[old]
          guard = choice.guard
          high, low = {choice.high, fresh}, {choice.low, fresh}
        elsif fresh.is_a?(Int32)
          choice = right[fresh]
          guard = choice.guard
          high, low = {old, choice.high}, {old, choice.low}
        else
          return true if old == fresh
          return false unless old.receiver_id == fresh.receiver_id
          merge = fresh.source
          return false unless merge.is_a?(NativeInstanceFieldMerge) && (guard = merge.guard)
          high = {old, fresh.copy_with(source: merge.then_source)}
          low = {old, fresh.copy_with(source: merge.else_source)}
        end
        axis, cut = guard.parameter_id, guard.threshold
        prior = @ranges[axis]
        if (decision = prior.decide(cut)).nil?
          @ranges[axis] = prior.branch(cut, true)
          same = compare(left, right, high[0], high[1], depth + 1, proof)
          @ranges[axis] = prior.branch(cut, false)
          same &&= compare(left, right, low[0], low[1], depth + 1, proof)
          @ranges[axis] = prior
          same
        else
          proof.try &.record_decision(axis, cut, decision)
          pair = decision ? high : low
          compare(left, right, pair[0], pair[1], depth + 1, proof)
        end
      end
    end

    # One trace cursor per method and one field map per object. Publish only after the complete chain
    # has matched the sealed access trace, including discarded calls.
    private class FieldTracker
      @projections : Array(ProjectionProof)?
      getter equivalence : ProjectionEquivalence?
      @last_link_store = 0
      getter external_receivers = {} of ProjectNativeInstanceIROperation => Int32
      getter image_calls = {} of ProjectNativeInstanceIROperation => NativeInstanceImageCall
      @current = FieldState.new
      @cursor = 0
      @merges = NativeInstanceLiveMerges.new
      @required_stores : NativeInstanceRequiredStores?
      getter materializations : Hash(ProjectNativeInstanceIROperation, Array(NativeInstanceFieldMaterialization))?
      @last_materialized : Hash(Int32, FieldState)?

      def initialize(
        @allocation : ProjectNativeInstanceIROperation,
        @accesses : Array(ProjectNativeInstanceFieldAccess),
        mode : NativeInstanceOptimizationMode,
        @virtual : Bool,
        @partial : Set(Int32)? = nil,
        *,
        @equivalence : ProjectionEquivalence? = nil,
      )
        # In SROA the empty set suppresses all in-leaf stores. Each dirty
        # definition is written back by the caller at its next boundary.
        @required_stores = NativeInstanceRequiredStores.new if mode.elide_local_stores? || mode.scalar_replace_local_fields?
        if mode.scalar_replace_local_fields?
          @materializations = {} of ProjectNativeInstanceIROperation => Array(NativeInstanceFieldMaterialization)
          @last_materialized = {} of Int32 => FieldState
        end
      end

      def track(plan, ir, scalar_counts) : Hash(ProjectNativeInstanceIROperation, NativeInstanceForwardedField)?
        operations = ir.operations
        links = ProjectNativeInstanceLinkStates.for_analysis(ir.method)
        states = {} of Int32 => Tuple(ProjectNativeInstanceIROperation, FieldState)
        chain = {} of ProjectNativeInstanceIROperation => NativeInstanceForwardedField
        last_call : ProjectNativeInstanceIROperation? = nil
        operations.each_with_index do |op, index|
          case op.kind
          when .allocate?
            id = op.result_id
            return unless id && !states.has_key?(id)
            @projections = nil
            mark_boundary(states, op) unless @partial.try(&.includes?(id))
            states[id] = {op, FieldState.new}
          when .initialize_field?
            id = op.receiver_id
            state = id ? states[id]? : nil
            return unless state
            @allocation, @current = state
            field = op.field
            return unless field && matches?(field, op)
            @cursor += 1
            # Record identity separately from scalar definitions. Physical
            # objects still require eager strong stores.
            if field.value_type.kind.reference?
              source = op.left_id
              return unless id && source && !links.first.has_key?({id, field})
              links.store(id, field, source)
              next
            end
            return unless field.value_type.scalar? && !@current.has_key?(field)
            @current[field] = op
          when .call_int32?
            id = op.receiver_id
            state = id ? states[id]? : nil
            return unless state
            @allocation, @current = state
            return unless @current.size == scalar_counts[id]?
            call = op.scalar_call
            return unless call && id && (method_index = plan.program.method_index?(call.target.method))
            target = call.target
            leaf = plan.program.method_ir_at(method_index)
            if child = call.reference_id
              # Replay even a virtual setter against the exact field trace.
              # Its validated body cannot allocate or read scalar state.
              store = target.local_reference_setter
              emitted = leaf.local_reference_setter
              return unless store && emitted && !call.projection &&
                            store.field.same?(emitted.field) && store.source.source_ref == emitted.source.source_ref &&
                            links.first.has_key?({id, store.field})
              witness = ProjectNativeInstanceFieldWitness.new(@allocation.source, store.field.declaration, store.source)
              access = ProjectNativeInstanceFieldAccess.new(ProjectNativeInstanceIROperationKind::FieldWrite, witness)
              visited = ProjectNativeInstanceProjectionEffect.visit_setter(ir, op, states) do |_, write|
                next unless write
                return unless @accesses[@cursor]? == access
                @cursor += 1
              end
              return unless visited
              invalidate(store.field, conditional: !call.choice.nil?)
              @last_link_store = @cursor
              links.store(id, store.field, child, call.choice)
              return if links.exhausted?
              next
            end
            projection = call.projection
            first_access = @cursor
            if projection
              first = resolve_projection(op, links.first, states, scalar_counts, ir, leaf)
              return unless first
              if @external_receivers.has_key?(op)
                # After a choice, every link state must reach this formal.
                links.each do |path, index|
                  next if index.zero?
                  return unless resolve_projection(op, path, states, scalar_counts, ir, leaf) == first
                end
                last_call = op
                next
              end
              id = first
            elsif image_call?(id, target, leaf)
              image = track_image_call(plan, op, target, leaf)
              return unless image
              @image_calls[op] = image
              last_call = op
              next
            end
            forward = track_call(op, id, target, leaf)
            return unless forward
            states[id] = {@allocation, @current}
            if projection && links.conditional?
              read = leaf.projected_scalar_read
              source_read = target.projected_scalar_read
              return unless read && source_read && (field = read.field)
              definitions = [NativeInstanceFieldDefinition.new(id, forward.source_for(read))]
              links.each do |path, index|
                next if index.zero?
                second = resolve_projection(op, path, states, scalar_counts, ir, leaf)
                return unless second && !@external_receivers.has_key?(op) && matches?(field, source_read)
                @cursor += 1
                other = @current[field]?
                return unless other
                definitions << NativeInstanceFieldDefinition.new(second, other)
              end
              if selected = project_read(op, links, definitions, first_access)
                forward = forward.with_projection(selected)
              end
            end
            chain[op] = forward
            last_call = op
          when .return_value?
            if @partial
              return unless index == operations.size - 1
              unless op.return_choice
                return unless op.left_id && op.left_id == ir.returned_local_allocation.try(&.result_id)
              end
            else
              return unless index == operations.size - 1 && last_call && op.left_id == last_call.result_id
            end
            mark_boundary(states, op)
          else
            return
          end
        end
        return unless (last_call || @partial) && @cursor == @accesses.size && states.all? { |id, state| state[1].size == scalar_counts[id]? }
        chain
      end

      private def invalidate(field, conditional : Bool) : Nil
        return unless proofs = @projections
        proofs.reject! do |proof|
          next false unless proof.depends_on?(@allocation, field)
          proof.pending = true if conditional
          !conditional
        end
      end

      # A setter can split, merge or reorder maps even on another holder.
      # Compare vectors only within one selector. Across setters only a
      # surviving path proves the same choice under the new numbering.
      private def project_read(op, links, definitions, first_access) : NativeInstanceFieldProjection?
        proofs = @projections ||= [] of ProjectionProof
        retained = 0
        projection = nil
        suspended = false
        proofs.each do |proof|
          retained += proof.definitions.size
          if proof.pending
            suspended = true
            next
          end
          if proof.last_link_store == @last_link_store
            next unless proof.definitions == definitions
            projection = proof.projection
          end
          return proof.projection if proof.same_path?(op)
        end
        projection ||= NativeInstanceFieldProjection.new(op, links, definitions)
        return if projection.size.zero?
        # A changed intermediate read does not disprove a later restoration.
        # Keep unmatched versions suspended in the same bounded table. Only a
        # hit exchanges its old dependencies for this read's complete trace.
        if suspended && (candidate = restored_proof(proofs, op, projection))
          proofs.delete(candidate)
          retained -= candidate.definitions.size
          projection = candidate.projection
        elsif suspended && projection.producer.same?(op) && projection.size > 1 && (checker = @equivalence)
          candidates = [] of NativeInstanceFieldProjection
          proofs.reverse_each do |proof|
            candidates << proof.projection if proof.pending && proof.same_path?(op)
          end
          projection = checker.reuse_branches(projection, candidates, !links.multi_input?)
        end
        # Two paths can share one SSA producer but lose different proofs
        # on the next store. Charge each path its own vector length.
        if retained + definitions.size <= ProjectNativeInstanceLinkStates::MAX_INDEPENDENT_STATES
          proofs << ProjectionProof.new(op, projection, definitions, @last_link_store, @accesses, first_access, @cursor)
        end
        projection
      end

      private def restored_proof(proofs, op, projection) : ProjectionProof?
        proofs.reverse_each do |proof|
          next unless proof.pending && proof.same_path?(op)
          if projection.producer.same?(op)
            checker = @equivalence ||= ProjectionEquivalence.new
            return proof if checker.equivalent?(proof.projection, projection)
          elsif proof.projection.same?(projection)
            # An active vector hit already proved this producer. Retire its
            # suspended copy for this path without comparing unrelated versions.
            return proof
          end
        end
        nil
      end

      # Repeated edges and cycles are finite because the source path has a fixed length.
      private def resolve_projection(op, links, states, scalar_counts, ir, leaf) : Int32?
        id = op.receiver_id.not_nil!
        call = op.scalar_call.not_nil!
        projection = call.projection.not_nil!
        @allocation, @current = states[id]
        projection.each_with_index do |step, step_index|
          read = step.target.reference_getter_read
          return unless read && (field = read.field) && matches?(field, read) && (source = links[{id, field}]?)
          @cursor += 1
          if child_state = states[source]?
            @allocation, @current = child_state
            return unless @current.size == scalar_counts[source]?
          else
            # Only a path that ends at a formal has a known target.
            formal = ir.formals[source]?
            origin = formal.try(&.parameter).try(&.syntax)
            return unless step_index == projection.size - 1 && formal && origin &&
                          formal.value_type.same_type?(field.value_type) &&
                          leaf.method.same?(call.target.method) && (external_read = leaf.projected_scalar_read) &&
                          (source_read = call.target.projected_scalar_read)
            # Each caller lowers its own copy of the leaf. The access trace
            # names the source handles of that copy, not of the emitted one.
            scalar = external_read.field
            return unless scalar && source_read.field.try(&.same?(scalar)) &&
                          source_read.source.source_ref == external_read.source.source_ref &&
                          matches?(scalar, source_read, origin)
            @cursor += 1
            @external_receivers[op] = source
          end
          id = source
        end
        id
      end

      # Every allocation can request GC. Preserve each object's last field
      # definitions there and at exit, including definitions on either arm.
      private def mark_boundary(states : Hash(Int32, Tuple(ProjectNativeInstanceIROperation, FieldState)), op : ProjectNativeInstanceIROperation) : Nil
        return if @virtual || states.empty?
        if boundaries = @materializations
          entries = [] of NativeInstanceFieldMaterialization
          states.each do |id, (_, fields)|
            next if @partial.try(&.includes?(id))
            previous = @last_materialized.not_nil![id] ||= FieldState.new
            fields.each do |field, source|
              next if previous[field]?.try(&.same?(source))
              entries << NativeInstanceFieldMaterialization.new(id, field, source)
              NativeInstanceForwardedField.register_sources([source] of NativeInstanceFieldSource, @merges) if source.is_a?(NativeInstanceFieldMerge)
              previous[field] = source
            end
          end
          boundaries[op] = entries unless entries.empty?
          return
        end
        required = @required_stores
        return unless required
        pending = [] of NativeInstanceFieldSource
        states.each_value { |_, fields| fields.each_value { |source| pending << source } }
        visited = Set(NativeInstanceFieldMerge).new
        while source = pending.pop?
          case source
          when NativeInstanceFieldWrite
            required << {source.call, source.write}
          when NativeInstanceFieldMerge
            next unless visited.add?(source)
            pending << source.then_source << source.else_source
          end
        end
      end

      private def track_call(call, receiver_id, target, leaf) : NativeInstanceForwardedField?
        return if target.reference_tail || leaf.reference_tail || target.allocation || leaf.allocation
        return unless target.method.same?(leaf.method) && target.inventory.same?(leaf.inventory)
        # One pass cannot follow the fields through a loop, and it knows no
        # array elements. A straight computation from one field read has
        # neither.
        return if (target.int32_body? || leaf.int32_body?) && !(target.projected_scalar_read && leaf.projected_scalar_read)
        operations = leaf.operations
        nested = target.operations
        return unless operations.size == nested.size

        # A read is an alias of the stored SSA value. Computing a scalar,
        # even a checked one, never changes the field until the write.
        sources = {} of ProjectNativeInstanceIROperation => NativeInstanceFieldSource
        branches = [] of Tuple(FieldState, FieldState?, NativeInstanceFieldGuard?)
        operations.each_with_index do |op, index|
          source_op = nested[index]
          return unless op.kind == source_op.kind && op.source.source_ref == source_op.source.source_ref
          case op.kind
          when .field_if?
            # Keep the entry untouched until the else arm starts. The two
            # paths share definitions, never the table being updated.
            # The sealed leaf compares a field or its argument with zero
            # or that argument. Only an unmodified field initializer can
            # translate its left operand to a signed caller axis.
            guard = nil
            if index > 0 && (read = operations[index - 1]).kind.field_read? && read.result_id == op.left_id
              source = sources[read]?
              if source.is_a?(ProjectNativeInstanceIROperation) && source.kind.initialize_field? && (formal = source.left_id)
                # A parameter or a computed bound is not a fixed cut on that axis.
                bound = op.right_id ? call.scalar_call.not_nil!.argument : 0
                guard = NativeInstanceFieldGuard.new(formal, bound) if bound.is_a?(Int32)
              end
            end
            branches << {@current, nil, guard}
            @current = @current.dup
          when .field_else?
            frame = branches.pop?
            return unless frame && frame[1].nil?
            branches << {frame[0], @current, frame[2]}
            @current = frame[0]
          when .field_end?
            frame = branches.pop?
            return unless frame && (then_exit = frame[1])
            then_exit.each do |field, then_source|
              else_source = @current[field]
              next if then_source.same?(else_source)
              @current[field] = NativeInstanceFieldMerge.new(call, op, field, then_source, else_source, frame[2])
            end
          when .field_read?, .field_write?
            field = op.field
            return unless op.receiver_id == 0 && field && @current.has_key?(field) &&
                          source_op.field.try(&.same?(field)) &&
                          matches?(field, source_op)
            @cursor += 1
            if op.kind.field_write?
              invalidate(field, conditional: !branches.empty?)
              @current[field] = NativeInstanceFieldWrite.new(call, op)
            else
              sources[op] = @current[field]
            end
          when .int32_arithmetic?, .constant_int32?
            # The emitter replays arithmetic, including unused checked results.
          when .return_value?
            return unless index == operations.size - 1
          else
            return
          end
        end
        return unless branches.empty? && !sources.empty?
        NativeInstanceForwardedField.new(call, receiver_id, leaf, sources, @merges, @required_stores)
      end

      private def image_call?(receiver_id, target, leaf) : Bool
        return false unless @virtual || @partial.try(&.includes?(receiver_id))
        target.int32_body? && leaf.int32_body? && !(target.projected_scalar_read && leaf.projected_scalar_read)
      end

      private def track_image_call(plan, call, target, leaf) : NativeInstanceImageCall?
        entries = {} of ProjectNativeInstanceField => NativeInstanceFieldSource
        written = Set(ProjectNativeInstanceField).new
        return unless visit_image_body(plan, target, leaf, [target.method], entries, written)
        NativeInstanceForwardedField.register_sources(entries.values, @merges)
        written.each do |field|
          invalidate(field, conditional: false)
          @current[field] = NativeInstanceFieldExit.new(call, field)
        end
        NativeInstanceImageCall.new(entries, written.to_a)
      end

      # Match every field access of the method against the sealed trace, which
      # follows the calls on `self` and has the body of a loop once. A field
      # that only one path writes is also an entry, so its old value survives
      # on the other paths.
      private def visit_image_body(plan, target, leaf, path, entries, written) : Bool
        return false if target.reference_tail || leaf.reference_tail || target.allocation || leaf.allocation
        return false unless target.method.same?(leaf.method) && target.inventory.same?(leaf.inventory)
        operations = leaf.operations
        nested = target.operations
        return false unless operations.size == nested.size
        operations.each_with_index do |op, index|
          source_op = nested[index]
          return false unless op.kind == source_op.kind && op.source.source_ref == source_op.source.source_ref
          case op.kind
          when .field_read?, .field_write?
            field = op.field
            return false unless op.receiver_id == 0 && field && field.value_type.scalar? &&
                                source_op.field.try(&.same?(field)) && (source = @current[field]?) &&
                                matches?(field, source_op)
            @cursor += 1
            entries[field] = source
            written << field if op.kind.field_write?
          when .call_self?
            method = op.inner_call.try(&.target.method)
            inner = source_op.inner_call.try(&.target)
            return false unless op.receiver_id == 0 && method && inner && inner.method.same?(method)
            # A recursive call repeats accesses that are already entries.
            next if path.includes?(method)
            return false unless method_index = plan.program.method_index?(method)
            path << method
            return false unless visit_image_body(plan, inner, plan.program.method_ir_at(method_index), path, entries, written)
            path.pop
          when .field_if?, .field_else?, .field_end?, .int32_arithmetic?, .constant_int32?,
               .loop_start?, .loop_condition?, .loop_forever?, .loop_end?, .condition_test?, .jump?, .jump_label?,
               .local_read?, .local_write?
            # The called function keeps its own control flow and locals.
          when .return_value?
            return false unless index == operations.size - 1
          else
            return false
          end
        end
        true
      end

      private def matches?(field, operation, origin = @allocation.source) : Bool
        access = @accesses[@cursor]?
        return false unless access && access.kind == operation.kind
        access.witness == ProjectNativeInstanceFieldWitness.new(origin, field.declaration, operation.source)
      end
    end
  end
end
