require "./project_native_instance_ir"

module AdamasV2
  enum ProjectNativeInstanceEscape
    NoEscape
    EscapesToCaller
    Unknown
  end

  enum ProjectNativeInstanceEscapeUnknown
    MissingAllocation
    BudgetExhausted
    UncoveredUse
  end

  record ProjectNativeInstanceEscapeFact,
    escape : ProjectNativeInstanceEscape,
    scope : ProjectHirNodeHandle,
    allocation : ProjectHirNodeHandle?,
    evidence : Array(ProjectHirNodeHandle),
    dependencies : Array(ProjectHirNodeHandle),
    unknown_reason : ProjectNativeInstanceEscapeUnknown?

  # Read-only query for one allocation in sealed, straight-line method IR.
  # A local result requires coverage of every use, including the called leaf.
  class ProjectNativeInstanceEscapeAnalysis
    def self.query(ir : ProjectNativeInstanceMethodIR, max_operations : Int32) : ProjectNativeInstanceEscapeFact
      raise ArgumentError.new("escape query requires a sealed instance method") unless ir.class == ProjectNativeInstanceMethodIR
      raise ArgumentError.new("escape operation budget must be nonnegative") if max_operations < 0
      new(ir.method.declaration, ir.allocation, max_operations).analyze(ir)
    end

    private def initialize(
      @scope : ProjectHirNodeHandle,
      @allocation : ProjectNativeInstanceIROperation?,
      @remaining : Int32,
    )
      @evidence = [] of ProjectHirNodeHandle
      @dependencies = [] of ProjectHirNodeHandle
    end

    protected def analyze(ir : ProjectNativeInstanceMethodIR) : ProjectNativeInstanceEscapeFact
      allocation = @allocation
      allocation_id = allocation.try(&.result_id)
      return unknown(ProjectNativeInstanceEscapeUnknown::MissingAllocation) unless allocation && allocation_id

      scalar_result = nil
      ir.operations.each do |operation|
        return unknown(ProjectNativeInstanceEscapeUnknown::BudgetExhausted) unless cover(operation)
        case operation.kind
        when .allocate?
          return unknown(ProjectNativeInstanceEscapeUnknown::UncoveredUse) unless operation.same?(allocation)
        when .initialize_field?
          # Using the new object as the destination of an Int32 store
          # does not publish it. Storing its address would be a new use.
          unless operation.receiver_id == allocation_id && operation.left_id != allocation_id &&
                 operation.field.try(&.value_type.kind.int32?)
            return unknown(ProjectNativeInstanceEscapeUnknown::UncoveredUse)
          end
        when .call_int32?
          call = operation.scalar_call
          unless call && operation.receiver_id == allocation_id
            return unknown(ProjectNativeInstanceEscapeUnknown::UncoveredUse)
          end
          @dependencies << call.target.method.declaration
          if reason = cover_leaf(call.target)
            return unknown(reason)
          end
          scalar_result = operation.result_id
        when .return_value?
          if operation.left_id == allocation_id
            return fact(ProjectNativeInstanceEscape::EscapesToCaller)
          end
          if scalar_result && operation.left_id == scalar_result
            return fact(ProjectNativeInstanceEscape::NoEscape)
          end
        else
          return unknown(ProjectNativeInstanceEscapeUnknown::UncoveredUse)
        end
      end
      unknown(ProjectNativeInstanceEscapeUnknown::UncoveredUse)
    end

    private def cover_leaf(ir : ProjectNativeInstanceMethodIR) : ProjectNativeInstanceEscapeUnknown?
      ir.operations.each do |operation|
        return ProjectNativeInstanceEscapeUnknown::BudgetExhausted unless cover(operation)
        safe = case operation.kind
               when .field_read?
                 operation.receiver_id == 0 && operation.field.try(&.value_type.kind.int32?) == true
               when .field_write?
                 operation.receiver_id == 0 && operation.left_id != nil && operation.left_id != 0 &&
                   operation.field.try(&.value_type.kind.int32?) == true
               when .field_if?, .field_else?, .field_end?,
                    .checked_add_int32?, .wrapping_add_int32?, .wrapping_subtract_int32?
                 # Both arms are covered. Sealed conditions consume only scalars.
                 true
               when .return_value?
                 operation.left_id != 0 && ir.method.result_type.kind.int32?
               else
                 false
               end
        return ProjectNativeInstanceEscapeUnknown::UncoveredUse unless safe
      end
      nil
    end

    private def cover(operation : ProjectNativeInstanceIROperation) : Bool
      return false if @remaining == 0
      @remaining -= 1
      @evidence << operation.source
      true
    end

    private def unknown(reason : ProjectNativeInstanceEscapeUnknown) : ProjectNativeInstanceEscapeFact
      fact(ProjectNativeInstanceEscape::Unknown, reason)
    end

    private def fact(escape : ProjectNativeInstanceEscape, reason : ProjectNativeInstanceEscapeUnknown? = nil) : ProjectNativeInstanceEscapeFact
      ProjectNativeInstanceEscapeFact.new(escape, @scope, @allocation.try(&.source), @evidence, @dependencies, reason)
    end
  end
end
