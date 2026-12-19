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
    unknown_reason : ProjectNativeInstanceEscapeUnknown? do
    # Facts share the covered method trace. Do not expose its mutable storage.
    def evidence : Array(ProjectHirNodeHandle)
      @evidence.dup
    end

    def dependencies : Array(ProjectHirNodeHandle)
      @dependencies.dup
    end
  end

  # Cover the method once and issue one fact per allocation only after the
  # complete use trace has been checked. The budget includes each leaf invocation.
  class ProjectNativeInstanceEscapeAnalysis
    def self.query(ir : ProjectNativeInstanceMethodIR, max_operations : Int32) : ProjectNativeInstanceEscapeFact
      facts = query_all(ir, max_operations)
      return facts.first if facts.size == 1
      reason = facts.empty? ? ProjectNativeInstanceEscapeUnknown::MissingAllocation : ProjectNativeInstanceEscapeUnknown::UncoveredUse
      ProjectNativeInstanceEscapeFact.new(ProjectNativeInstanceEscape::Unknown, ir.method.declaration,
        ir.allocation.try(&.source), [] of ProjectHirNodeHandle, [] of ProjectHirNodeHandle, reason)
    end

    def self.query_all(ir : ProjectNativeInstanceMethodIR, max_operations : Int32) : Array(ProjectNativeInstanceEscapeFact)
      raise ArgumentError.new("escape query requires a sealed instance method") unless ir.class == ProjectNativeInstanceMethodIR
      raise ArgumentError.new("escape operation budget must be nonnegative") if max_operations < 0
      new(ir.method.declaration, max_operations).analyze(ir)
    end

    private def initialize(@scope : ProjectHirNodeHandle, @remaining : Int32)
      @evidence = [] of ProjectHirNodeHandle
      @dependencies = [] of ProjectHirNodeHandle
    end

    protected def analyze(ir : ProjectNativeInstanceMethodIR) : Array(ProjectNativeInstanceEscapeFact)
      allocations = ir.allocations
      by_id = {} of Int32 => ProjectNativeInstanceIROperation
      returned_id : Int32? = nil
      scalar_result : Int32? = nil
      reason : ProjectNativeInstanceEscapeUnknown? = nil
      ir.operations.each do |operation|
        unless cover(operation)
          reason = ProjectNativeInstanceEscapeUnknown::BudgetExhausted
          break
        end
        case operation.kind
        when .allocate?
          id = operation.result_id
          unless id && !by_id.has_key?(id)
            reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
            break
          end
          by_id[id] = operation
        when .initialize_field?
          receiver = operation.receiver_id
          value = operation.left_id
          unless receiver && by_id.has_key?(receiver) && (!value || !by_id.has_key?(value)) &&
                 operation.field.try(&.value_type.kind.int32?)
            reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
            break
          end
        when .call_int32?
          call = operation.scalar_call
          receiver = operation.receiver_id
          unless call && receiver && by_id.has_key?(receiver) && !call.target.reference_tail
            reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
            break
          end
          @dependencies << call.target.method.declaration
          if failure = cover_leaf(call.target)
            reason = failure
            break
          end
          scalar_result = operation.result_id
        when .return_value?
          value = operation.left_id
          if value && by_id.has_key?(value)
            returned_id = value
          elsif !scalar_result || operation.left_id != scalar_result
            reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
            break
          end
        else
          reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
          break
        end
      end
      reason ||= ProjectNativeInstanceEscapeUnknown::UncoveredUse unless by_id.size == allocations.size && (returned_id || scalar_result)
      allocations.map do |allocation|
        escape = if reason
                   ProjectNativeInstanceEscape::Unknown
                 elsif allocation.result_id == returned_id
                   ProjectNativeInstanceEscape::EscapesToCaller
                 else
                   ProjectNativeInstanceEscape::NoEscape
                 end
        ProjectNativeInstanceEscapeFact.new(escape, @scope, allocation.source, @evidence, @dependencies, reason)
      end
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
  end
end
