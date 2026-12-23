require "bit_array"
require "./project_native_instance_emission_plan"

module AdamasV2
  # A lower bound for pricing search visits only. Actual loans still
  # require exact replay of both endpoints and a match on every arm.
  class NativeInstanceRootLoanRequests
    private record Request, first : Int32, deadline : Int32
    private record OffsetRequest, first : Int32, deadlines : Array(Int32)

    @by_width = {} of Int32 => Array(Request)
    @offsets : Hash(Int32, Array(OffsetRequest))?

    def initialize(plan : ProjectNativeInstanceEmissionPlan, projection : Array(Int32?)?)
      @price_fragments = plan.runtime_facts.prices_root_fragments?
      @projection = projection
      if plan.runtime_facts.prices_root_offsets?
        @offsets = {} of Int32 => Array(OffsetRequest)
        origins = {} of ProjectNativeInstanceMethodIR => BitArray
      end
      uses = {} of ProjectNativeInstanceReference => Int32
      instructions = plan.program.instructions
      (instructions.size - 1).downto(0) do |index|
        case op = instructions[index]
        when ProjectNativeInstanceConstructInstruction
          ref = ProjectNativeInstanceRootRef.new(op.logical_object_id)
          record_request(plan.construction_root_slot(ref.slot), 1, uses.delete(ref) || index)
          op.initial_values.each do |input|
            uses[input] ||= index if input.is_a?(ProjectNativeInstanceRootRef)
          end
        when ProjectNativeInstanceInvocation
          uses[op.receiver] ||= index
          op.argument_count.times do |i|
            input = op.argument_at(i)
            uses[input] ||= index if input.is_a?(ProjectNativeInstanceReference)
          end
          ir = op.method_ir
          next unless ir.method.result_type.kind.reference?
          deadline = uses.delete(ProjectNativeInstanceResultRef.new(op.result_id)) || index
          if first = plan.invocation_root_slot(op.result_id)
            # A returned origin survives SROA. At least one surviving
            # member must therefore last through a direct use of the result.
            count = ir.allocation_count
            width = projection ? (first...(first + count)).count { |slot| projection[slot] } : count
            if origins && width > 1
              # Scalar dominance does not imply dominance at each offset.
              # Keep all vectors in reverse call order, before pruning.
              returned = origins[ir] ||= returned_origins(ir)
              bounds = Array(Int32).new(width)
              count.times do |offset|
                next if projection && !projection[first + offset]
                bounds << (returned[offset] ? deadline : index)
              end
              (@offsets.not_nil![width] ||= [] of OffsetRequest) << OffsetRequest.new(first, bounds)
            end
            record_request(first, width, deadline) if width > 0
          elsif formal = ir.forwarded_reference_formal
            # Both operands were used now. Only the forwarded one is
            # required later. A getter does not forward its receiver.
            source = formal.value_id == 0 ? op.receiver : op.argument.as(ProjectNativeInstanceReference)
            uses[source] = Math.max(uses[source], deadline)
          end
        end
      end
    end

    # Replay touches every possible returned origin on each direct use.
    # Other members can die at creation. Do not infer indirect uses here.
    private def returned_origins(ir : ProjectNativeInstanceMethodIR) : BitArray
      returned = BitArray.new(ir.allocation_count)
      if choice = ir.return_choice
        ids = Set(Int32).new
        choice.each_guard do |guard|
          ids << guard.then_id unless guard.then_choice
          ids << guard.else_id unless guard.else_choice
        end
        ir.allocations.each_with_index do |op, i|
          returned[i] = ids.includes?(op.result_id.not_nil!)
        end
      elsif ordinal = ir.returned_allocation_index
        returned[ordinal] = true
      end
      returned
    end

    # Only for the scalar prefilter, a later request of equal width with
    # an earlier or equal deadline dominates this one for every lender.
    private def record_request(first, width, deadline) : Nil
      entries = @by_width[width] ||= [] of Request
      return if (previous = entries.last?) && previous.deadline <= deadline
      entries << Request.new(first, deadline)
    end

    def minimum_width_after(first : Int32, arms : Hash(Int32, Array(Int32)), last : Array(Int32)) : Int32?
      # A singleton fits any sufficiently long-lived slot. Avoid building
      # run summaries when it already sets the cheapest search price.
      deadline = arms.each_value.min_of { |drops| drops.max_of { |slot| last[slot] } }
      return 1 if later_request?(first, 1, deadline)
      limit = arms.each_value.min_of(&.size)
      return if limit < 2
      limits = run_deadlines(arms, last, limit) if @price_fragments
      offsets = @offsets
      remaining = offsets ? arms.each_value.sum(&.size) : 0
      2.upto(limit) do |width|
        bound = limits ? limits[width] : deadline
        break if bound < 0
        next unless later_request?(first, width, bound)
        return width unless offsets
        # Share one comparison per charged drop across all widths, starts
        # and requests. An inconclusive window keeps the coarse price.
        offsets[width].each do |request|
          break if request.first <= first
          fits = fits_each_arm?(request.deadlines, arms, last) do
            return width if remaining == 0
            remaining -= 1
          end
          return width if fits
        end
      end
      nil
    end

    # One request must fit all arms, but its starting rank can vary.
    private def fits_each_arm?(deadlines, arms, last, & : ->) : Bool
      arms.each_value.all? do |drops|
        (0..(drops.size - deadlines.size)).any? do |start|
          base = rank(drops[start])
          deadlines.each_with_index.all? do |required, offset|
            yield
            slot = drops[start + offset]
            rank(slot) == base + offset && last[slot] >= required
          end
        end
      end
    end

    private def rank(slot : Int32) : Int32
      (projection = @projection) ? projection[slot].not_nil! : slot
    end

    private def later_request?(first, width, deadline) : Bool
      entries = @by_width[width]? || return false
      latest = entries.bsearch { |request| request.deadline <= deadline }
      !latest.nil? && latest.first > first
    end

    # Every slot in a run of length L belongs to a window of any width
    # up to L. Use only that run's peak lifetime for those widths. The
    # sum of run lengths is bounded by the charged branch matrix.
    private def run_deadlines(arms, last, limit) : Array(Int32)
      limits = Array.new(limit + 1, Int32::MAX)
      best = Array.new(limit + 1, -1)
      arms.each_value do |drops|
        best.fill(-1)
        length = 0
        peak = -1
        drops.each_with_index do |slot, i|
          length += 1
          peak = Math.max(peak, last[slot])
          if following = drops[i + 1]?
            next if rank(slot) + 1 == rank(following)
          end
          2.upto(Math.min(length, limit)) { |width| best[width] = Math.max(best[width], peak) }
          length = 0
          peak = -1
        end
        2.upto(limit) { |width| limits[width] = Math.min(limits[width], best[width]) }
      end
      limits
    end
  end
end
