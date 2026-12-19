require "./project_native_instance_ir"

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
      allocation = ir.allocation
      ir.operations.each do |operation|
        return ProjectNativeInstanceTaintGap::BudgetExhausted unless cover(operation.source)
        case operation.kind
        when .allocate?
          return ProjectNativeInstanceTaintGap::UncoveredOperation unless operation.same?(allocation)
        when .initialize_field?
          initializer = operation.initializer
          field = operation.field
          unless allocation && operation.receiver_id == allocation.result_id && initializer && field
            return ProjectNativeInstanceTaintGap::UncoveredOperation
          end
          @dependencies << initializer.method.declaration unless @field_initialization
          witness = ProjectNativeInstanceFieldWitness.new(allocation.source, field.declaration, operation.source)
          @field_initialization ||= witness
          @field_accesses << ProjectNativeInstanceFieldAccess.new(operation.kind, witness)
        when .call_int32?
          call = operation.scalar_call
          unless allocation && operation.receiver_id == allocation.result_id && call && call.target.allocation.nil?
            return ProjectNativeInstanceTaintGap::UncoveredOperation
          end
          @dependencies << call.target.method.declaration
          # The scalar taint query predates recursive reference-tail bodies.
          # Do not recursively descend through a newly admitted edge it does
          # not model; that could either claim closed coverage or recurse
          # indefinitely. Local positive observations above remain useful.
          return ProjectNativeInstanceTaintGap::UncoveredOperation if call.target.reference_tail
          if gap = cover_method(call.target, allocation.source)
            return gap
          end
        when .field_read?
          field = operation.field
          unless operation.receiver_id == 0 && field
            return ProjectNativeInstanceTaintGap::UncoveredOperation
          end
          witness = ProjectNativeInstanceFieldWitness.new(receiver_origin, field.declaration, operation.source)
          @field_read ||= witness
          @field_accesses << ProjectNativeInstanceFieldAccess.new(operation.kind, witness)
        when .field_write?
          field = operation.field
          unless operation.receiver_id == 0 && operation.left_id && operation.left_id != 0 &&
                 field && field.value_type.kind.int32?
            return ProjectNativeInstanceTaintGap::UncoveredOperation
          end
          witness = ProjectNativeInstanceFieldWitness.new(receiver_origin, field.declaration, operation.source)
          @field_accesses << ProjectNativeInstanceFieldAccess.new(operation.kind, witness)
        when .field_if?, .field_else?, .field_end?,
             .checked_add_int32?, .wrapping_add_int32?, .wrapping_subtract_int32?, .return_value?
          # Structural coverage includes both arms in source order. Only
          # explicit reads and writes contribute access witnesses.
        else
          return ProjectNativeInstanceTaintGap::UncoveredOperation
        end
      end
      # A reference tail may contain a strong-field store or a recursive edge
      # that this older two-fact query does not cover. Keep any positive facts
      # already witnessed, but never turn that gap into KnownAbsent.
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
