require "set"
require "./project_native_instance_ir"
require "./project_native_instance_projection_effect"

module AdamasV2
  enum ProjectNativeInstanceEffectState
    KnownPresent
    KnownAbsent
    Unknown
  end

  enum ProjectNativeInstanceTaintGap
    BudgetExhausted
    UncoveredOperation
  end

  record ProjectNativeInstanceFieldWitness,
    receiver_origin : ProjectHirNodeHandle,
    field_declaration : ProjectHirNodeHandle,
    source : ProjectHirNodeHandle

  record ProjectNativeInstanceFieldAccess,
    kind : ProjectNativeInstanceIROperationKind,
    witness : ProjectNativeInstanceFieldWitness

  class ProjectNativeInstanceTaintSummary
    getter scope : ProjectHirNodeHandle
    getter field_read : ProjectNativeInstanceFieldWitness?
    getter field_initialization : ProjectNativeInstanceFieldWitness?
    getter coverage_gap : ProjectNativeInstanceTaintGap?

    protected def initialize(
      @scope : ProjectHirNodeHandle,
      @field_read : ProjectNativeInstanceFieldWitness?,
      @field_initialization : ProjectNativeInstanceFieldWitness?,
      @coverage_gap : ProjectNativeInstanceTaintGap?,
      evidence : Array(ProjectHirNodeHandle),
      dependencies : Array(ProjectHirNodeHandle),
      field_accesses : Array(ProjectNativeInstanceFieldAccess),
    )
      @evidence = evidence.dup
      @dependencies = dependencies.dup
      @field_accesses = field_accesses.dup
    end

    def evidence : Array(ProjectHirNodeHandle)
      @evidence.dup
    end

    def dependencies : Array(ProjectHirNodeHandle)
      @dependencies.dup
    end

    def field_accesses : Array(ProjectNativeInstanceFieldAccess)
      @field_accesses.dup
    end

    def field_read_state : ProjectNativeInstanceEffectState
      effect_state(@field_read)
    end

    def field_initialization_state : ProjectNativeInstanceEffectState
      effect_state(@field_initialization)
    end

    private def effect_state(witness : ProjectNativeInstanceFieldWitness?) : ProjectNativeInstanceEffectState
      return ProjectNativeInstanceEffectState::KnownPresent if witness
      return ProjectNativeInstanceEffectState::Unknown if @coverage_gap
      ProjectNativeInstanceEffectState::KnownAbsent
    end
  end

  # This query covers source field initialization, reads and scalar writes in the sealed
  # instance-method slice. Runtime allocation and root effects have their own contracts.
  class ProjectNativeInstanceTaintAnalysis
    @field_read : ProjectNativeInstanceFieldWitness? = nil
    @field_initialization : ProjectNativeInstanceFieldWitness? = nil

    def self.query(ir : ProjectNativeInstanceMethodIR, max_operations : Int32) : ProjectNativeInstanceTaintSummary
      raise ArgumentError.new("taint query requires a sealed instance method") unless ir.class == ProjectNativeInstanceMethodIR
      raise ArgumentError.new("taint operation budget must be nonnegative") if max_operations < 0
      new(max_operations).summarize(ir)
    end

    private def initialize(@remaining : Int32)
      @evidence = [] of ProjectHirNodeHandle
      @dependencies = [] of ProjectHirNodeHandle
      @field_accesses = [] of ProjectNativeInstanceFieldAccess
    end

    protected def summarize(ir : ProjectNativeInstanceMethodIR) : ProjectNativeInstanceTaintSummary
      scope = ir.method.declaration
      gap = cover_method(ir, scope)
      ProjectNativeInstanceTaintSummary.new(scope, @field_read, @field_initialization, gap, @evidence, @dependencies, @field_accesses)
    end

    private def cover_method(ir : ProjectNativeInstanceMethodIR, receiver_origin : ProjectHirNodeHandle) : ProjectNativeInstanceTaintGap?
      allocations = {} of Int32 => ProjectNativeInstanceIROperation
      bindings = ProjectNativeInstanceLocalLinks.new
      initialized = Set(Int32).new
      ir.operations.each do |operation|
        return ProjectNativeInstanceTaintGap::BudgetExhausted unless cover(operation.source)
        case operation.kind
        when .allocate?
          id = operation.result_id
          return ProjectNativeInstanceTaintGap::UncoveredOperation unless id && !allocations.has_key?(id)
          allocations[id] = operation
        when .initialize_field?
          id = operation.receiver_id
          initializer = operation.initializer
          field = operation.field
          allocation = id ? allocations[id]? : nil
          unless id && allocation && initializer && field
            return ProjectNativeInstanceTaintGap::UncoveredOperation
          end
          @dependencies << initializer.method.declaration if initialized.add?(id)
          ProjectNativeInstanceProjectionEffect.record_initialization(bindings, operation) if field.value_type.kind.reference?
          witness = ProjectNativeInstanceFieldWitness.new(allocation.source, field.declaration, operation.source)
          @field_initialization ||= witness
          @field_accesses << ProjectNativeInstanceFieldAccess.new(operation.kind, witness)
        when .call_int32?
          id = operation.receiver_id
          allocation = id ? allocations[id]? : nil
          call = operation.scalar_call
          unless allocation && call && call.target.allocation.nil?
            return ProjectNativeInstanceTaintGap::UncoveredOperation
          end
          if tail = call.target.reference_tail
            @dependencies << call.target.method.declaration
            store = ProjectNativeInstanceProjectionEffect.relink(operation, allocations, bindings)
            return ProjectNativeInstanceTaintGap::UncoveredOperation unless store
            return ProjectNativeInstanceTaintGap::BudgetExhausted unless cover(store.source) && cover(tail.base_source)
            witness = ProjectNativeInstanceFieldWitness.new(allocation.source, store.field.declaration, store.source)
            @field_accesses << ProjectNativeInstanceFieldAccess.new(ProjectNativeInstanceIROperationKind::FieldWrite, witness)
            next
          end
          target_origin = allocation.source
          if projection = call.projection
            holder = id.not_nil!
            projection.each_with_index do |step, index|
              current = allocations[holder]?
              return ProjectNativeInstanceTaintGap::UncoveredOperation unless current
              resolved = ProjectNativeInstanceProjectionEffect.step_origin(ir, holder, allocations, bindings, step)
              unless resolved && (index == projection.size - 1 || allocations.has_key?(resolved[0]))
                return ProjectNativeInstanceTaintGap::UncoveredOperation
              end
              @dependencies << step.target.method.declaration
              if gap = cover_method(step.target, current.source)
                return gap
              end
              holder, target_origin = resolved
            end
            return ProjectNativeInstanceTaintGap::UncoveredOperation unless call.target.projected_scalar_read
          end
          @dependencies << call.target.method.declaration
          if gap = cover_method(call.target, target_origin)
            return gap
          end
        when .field_read?, .field_write?
          field = operation.field
          unless operation.receiver_id == 0 && field &&
                 (operation.kind.field_read? || (operation.left_id && operation.left_id != 0 && field.value_type.kind.int32?))
            return ProjectNativeInstanceTaintGap::UncoveredOperation
          end
          witness = ProjectNativeInstanceFieldWitness.new(receiver_origin, field.declaration, operation.source)
          @field_read ||= witness if operation.kind.field_read?
          @field_accesses << ProjectNativeInstanceFieldAccess.new(operation.kind, witness)
        when .field_if?, .field_else?, .field_end?,
             .checked_add_int32?, .wrapping_add_int32?, .wrapping_subtract_int32?, .return_value?
          # Structural coverage includes both arms in source order.
        else
          return ProjectNativeInstanceTaintGap::UncoveredOperation
        end
      end
      return ProjectNativeInstanceTaintGap::UncoveredOperation if ir.reference_tail
      nil
    end

    private def cover(source : ProjectHirNodeHandle) : Bool
      return false if @remaining == 0
      @remaining -= 1
      @evidence << source
      true
    end
  end
end
