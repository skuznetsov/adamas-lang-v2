require "./project_native_instance_emission_plan"

module AdamasV2
  # A lower bound for pricing search visits only. Actual loans still
  # require exact replay of both endpoints and a match on every arm.
  class NativeInstanceRootLoanRequests
    private record Request, first : Int32, deadline : Int32

    @by_width = {} of Int32 => Array(Request)

    def initialize(plan : ProjectNativeInstanceEmissionPlan, projection : Array(Int32?)?)
      @price_fragments = plan.runtime_facts.prices_root_fragments?
      @projection = projection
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

    # A later request of equal width with an earlier or equal deadline
    # dominates this one for every lender. Both keys decrease strictly.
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
      2.upto(limit) do |width|
        bound = limits ? limits[width] : deadline
        break if bound < 0
        return width if later_request?(first, width, bound)
      end
      nil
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
      projection = @projection
      arms.each_value do |drops|
        best.fill(-1)
        length = 0
        peak = -1
        drops.each_with_index do |slot, i|
          length += 1
          peak = Math.max(peak, last[slot])
          if following = drops[i + 1]?
            rank = projection ? projection[slot].not_nil! : slot
            next if rank + 1 == (projection ? projection[following] : following)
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
