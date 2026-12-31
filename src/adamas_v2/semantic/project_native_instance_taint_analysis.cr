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

    # `path` has the methods that run on the same receiver, down to this one.
    private def cover_method(ir : ProjectNativeInstanceMethodIR, receiver_origin : ProjectHirNodeHandle, path = [ir.method]) : ProjectNativeInstanceTaintGap?
      allocations = {} of Int32 => ProjectNativeInstanceIROperation
      bindings = ProjectNativeInstanceLinkStates.for_analysis(ir.method)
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
          if field.value_type.kind.reference?
            bindings.each { |links, _| ProjectNativeInstanceProjectionEffect.record_initialization(links, operation) }
          end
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
          if call.target.reference_tail
            @dependencies << call.target.method.declaration
            store = ProjectNativeInstanceProjectionEffect.visit_setter(ir, operation, allocations) do |source, write|
              return ProjectNativeInstanceTaintGap::BudgetExhausted unless cover(source)
              next unless write
              witness = ProjectNativeInstanceFieldWitness.new(allocation.source, write.field.declaration, source)
              @field_accesses << ProjectNativeInstanceFieldAccess.new(ProjectNativeInstanceIROperationKind::FieldWrite, witness)
            end
            return ProjectNativeInstanceTaintGap::UncoveredOperation unless store && call.reference_id
            bindings.store(id.not_nil!, store.field, call.reference_id.not_nil!, call.choice)
            return ProjectNativeInstanceTaintGap::BudgetExhausted if bindings.exhausted?
            next
          end
          if projection = call.projection
            first_target : Int32? = nil
            bindings.each do |links, _|
              target_origin = allocation.source
              holder = id.not_nil!
              projection.each_with_index do |step, index|
                current = allocations[holder]?
                return ProjectNativeInstanceTaintGap::UncoveredOperation unless current
                resolved = ProjectNativeInstanceProjectionEffect.step_origin(ir, holder, allocations, links, step)
                unless resolved && (allocations.has_key?(resolved[0]) || index == projection.size - 1)
                  return ProjectNativeInstanceTaintGap::UncoveredOperation
                end
                @dependencies << step.target.method.declaration
                if gap = cover_method(step.target, current.source)
                  return gap
                end
                holder, target_origin = resolved
              end
              unless ProjectNativeInstanceProjectionEffect.compatible_targets?(first_target, holder, allocations)
                return ProjectNativeInstanceTaintGap::UncoveredOperation
              end
              first_target ||= holder
              return ProjectNativeInstanceTaintGap::UncoveredOperation unless call.target.projected_scalar_read
              @dependencies << call.target.method.declaration
              if gap = cover_method(call.target, target_origin)
                return gap
              end
            end
          else
            @dependencies << call.target.method.declaration
            if gap = cover_method(call.target, allocation.source)
              return gap
            end
          end
        when .field_read?, .field_write?
          field = operation.field
          unless operation.receiver_id == 0 && field &&
                 (operation.kind.field_read? || (operation.left_id && operation.left_id != 0 && field.value_type.scalar?))
            return ProjectNativeInstanceTaintGap::UncoveredOperation
          end
          witness = ProjectNativeInstanceFieldWitness.new(receiver_origin, field.declaration, operation.source)
          @field_read ||= witness if operation.kind.field_read?
          @field_accesses << ProjectNativeInstanceFieldAccess.new(operation.kind, witness)
        when .array_read?, .array_write?
          unless operation.receiver_id == 0 && operation.field.try(&.value_type.kind.int32_array?) == true &&
                 operation.left_id.try(&.>(0)) == true && (operation.kind.array_read? || operation.right_id.try(&.>(0)) == true)
            return ProjectNativeInstanceTaintGap::UncoveredOperation
          end
        when .call_self?
          call = operation.inner_call
          unless call && operation.receiver_id == 0 && call.none?(0) && call.target.allocation.nil?
            return ProjectNativeInstanceTaintGap::UncoveredOperation
          end
          @dependencies << call.target.method.declaration
          # A recursive call adds no operation and no receiver.
          next if path.includes?(call.target.method)
          if gap = cover_method(call.target, receiver_origin, path + [call.target.method])
            return gap
          end
        when .call_field?
          # The receiver of the callee is another object, and nothing here
          # says where that one was created. In a cycle a second activation
          # can have another receiver, so the origin must not be passed on.
          return ProjectNativeInstanceTaintGap::UncoveredOperation
        when .return_value?
          operation.return_choice.try &.each_guard do |guard|
            unless cover(guard.condition) && cover(guard.then_call) && cover(guard.else_call)
              return ProjectNativeInstanceTaintGap::BudgetExhausted
            end
          end
        when .field_if?, .field_else?, .field_end?, .int32_arithmetic?,
             .loop_start?, .loop_condition?, .loop_forever?, .loop_end?, .condition_test?, .jump?, .jump_label?,
             .local_read?, .local_write?, .constant_int32?
          # Structural coverage includes both arms in source order, and the
          # body of a loop once.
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
