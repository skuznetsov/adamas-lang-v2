require "./project_native_instance_ir"
require "./project_native_instance_reference_flow"
require "set"

module AdamasV2
  enum ProjectNativeInstanceEscape
    NoEscape
    EscapesToCaller
    EscapesToForeignSlot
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

  record ProjectNativeInstanceForeignEscapeFact,
    escape : ProjectNativeInstanceEscape,
    unknown_reason : ProjectNativeInstanceEscapeUnknown?,
    retained_at : ProjectHirNodeHandle?,
    released_at : ProjectHirNodeHandle?,
    path : Array(ProjectNativeInstanceStrongEdge) do
    def path : Array(ProjectNativeInstanceStrongEdge)
      @path.dup
    end
  end

  # A reusable, source-scoped index of the foreign slot's strong closure.
  class ProjectNativeInstanceForeignEscapeAnalysis
    @allocations : Hash(Int32, ProjectNativeInstanceConstructInstruction)
    @retained_at : ProjectHirNodeHandle?
    @released_at : ProjectHirNodeHandle?
    @seen : Set(Int32)
    @parents : Hash(Int32, ProjectNativeInstanceStrongEdge?)
    @reason : ProjectNativeInstanceEscapeUnknown?

    def initialize(program : ProjectNativeInstanceProgram, max_operations : Int32)
      raise ArgumentError.new("foreign escape query requires a sealed instance program") unless program.class == ProjectNativeInstanceProgram
      raise ArgumentError.new("escape operation budget must be nonnegative") if max_operations < 0
      @allocations = program.constructions.to_h { |allocation| {allocation.logical_object_id, allocation} }
      region = program.foreign_retention
      @retained_at = region.try(&.retained_at)
      @released_at = region.try(&.released_at)
      @seen = Set(Int32).new
      @parents = {} of Int32 => ProjectNativeInstanceStrongEdge?
      @reason = nil
      unless region && (seed = @allocations[region.retained.slot]?)
        @reason = ProjectNativeInstanceEscapeUnknown::UncoveredUse
        return
      end
      if max_operations.zero?
        @reason = ProjectNativeInstanceEscapeUnknown::BudgetExhausted
        return
      end
      # The budget covers distinct reachable allocations after source replay.
      flow = ProjectNativeInstanceReferenceFlow.new(program)
      # Discover the root before traversing any edge. Its empty path
      # must survive both a self link and a return from another object.
      @parents[seed.logical_object_id] = nil
      pending = [seed]
      index = 0
      while index < pending.size
        holder = pending[index]
        index += 1
        if @seen.size == max_operations
          @reason ||= ProjectNativeInstanceEscapeUnknown::BudgetExhausted
          return
        end
        @seen.add(holder.logical_object_id)
        edges, unresolved = flow.foreign_strong_edges(holder)
        # Keep the first incomplete cause in breadth-first field order.
        @reason ||= ProjectNativeInstanceEscapeUnknown::UncoveredUse if unresolved
        edges.each do |edge|
          child_id = edge.retained.logical_object_id
          # Mark on enqueue, including siblings sharing a cyclic component.
          next if @parents.has_key?(child_id)
          @parents[child_id] = edge
          pending << edge.retained
        end
      end
    end

    def query(allocation : ProjectNativeInstanceConstructInstruction) : ProjectNativeInstanceForeignEscapeFact
      unless @allocations[allocation.logical_object_id]?.try(&.same?(allocation))
        return fact(:unknown, :uncovered_use, [] of ProjectNativeInstanceStrongEdge)
      end
      if @seen.includes?(allocation.logical_object_id)
        path = [] of ProjectNativeInstanceStrongEdge
        current = allocation.logical_object_id
        while edge = @parents[current]?
          path << edge
          current = edge.holder.logical_object_id
        end
        return fact(:escapes_to_foreign_slot, nil, path.reverse)
      end
      if reason = @reason
        return fact(:unknown, reason, [] of ProjectNativeInstanceStrongEdge)
      end
      fact(:no_escape, nil, [] of ProjectNativeInstanceStrongEdge)
    end

    private def fact(escape : ProjectNativeInstanceEscape, reason : ProjectNativeInstanceEscapeUnknown?, path : Array(ProjectNativeInstanceStrongEdge)) : ProjectNativeInstanceForeignEscapeFact
      # The interval is a witness for this allocation only when a path proves
      # membership in this capture's retained closure.
      retained = escape.escapes_to_foreign_slot? ? @retained_at : nil
      released = escape.escapes_to_foreign_slot? ? @released_at : nil
      ProjectNativeInstanceForeignEscapeFact.new(escape, reason, retained, released, path)
    end
  end

  # Cover the method once and issue one fact per allocation only after the
  # complete use trace has been checked. The budget includes each leaf invocation.
  class ProjectNativeInstanceEscapeAnalysis
    # This query covers only the private foreign slot's retention interval.
    # It makes no claim about general escape or the lifetime of the objects.
    def self.foreign_retention(
      program : ProjectNativeInstanceProgram,
      max_operations : Int32,
    ) : ProjectNativeInstanceForeignEscapeAnalysis
      ProjectNativeInstanceForeignEscapeAnalysis.new(program, max_operations)
    end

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
