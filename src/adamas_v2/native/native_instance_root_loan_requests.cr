require "./project_native_instance_emission_plan"

module AdamasV2
  # A lower bound for pricing search visits only. Actual loans still
  # require exact replay of both endpoints and a match on every arm.
  class NativeInstanceRootLoanRequests
    private record Request, first : Int32, deadline : Int32

    @by_width = {} of Int32 => Array(Request)

    def initialize(plan : ProjectNativeInstanceEmissionPlan, projection : Array(Int32?)?)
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
      # Each arm needs at least one sufficiently long-lived donor. The
      # number of widths inspected is bounded by the charged branch matrix.
      deadline = arms.each_value.min_of { |drops| drops.max_of { |slot| last[slot] } }
      1.upto(arms.each_value.min_of(&.size)) do |width|
        entries = @by_width[width]? || next
        latest = entries.bsearch { |request| request.deadline <= deadline }
        return width if latest && latest.first > first
      end
      nil
    end
  end
end
