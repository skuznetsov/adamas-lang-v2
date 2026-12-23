require "set"
require "./project_native_instance_emission_plan"

module AdamasV2
  # A closed, straight-line ownership proof for the hybrid runtime profile.
  # The proof permits owned storage without a GC allocation. One owner remains
  # live through the last use, including the complete joined-thread region.
  class NativeInstanceOwnership
    @atomic : Set(Int32)
    @drops : Array(Tuple(Int32, Int32)?)
    @roots : Set(Int32)
    @origins : Hash(Int32, Int32)

    private def initialize(@atomic : Set(Int32), @drops : Array(Tuple(Int32, Int32)?), @roots : Set(Int32), @origins : Hash(Int32, Int32))
    end

    # Only a freshly validated, exact emission plan can issue this proof. Any
    # unsupported instruction rejects the whole proof and keeps the GC path.
    def self.build(plan : ProjectNativeInstanceEmissionPlan) : NativeInstanceOwnership?
      unless plan.class == ProjectNativeInstanceEmissionPlan
        raise ProjectNativeInstanceEmissionPlanError.new("InvalidPlan", "ownership requires an exact emission plan")
      end
      plan.validate!
      return unless plan.runtime_facts.permits_local_arc?
      target = plan.runtime_facts.target_facts
      return unless target.declared_target == "aarch64-apple-darwin25.6.0" &&
                    target.normalized_llvm_triple == "arm64-apple-macosx26.0.0" &&
                    target.minimum_macos_version == "26.0"

      classes = {} of ProjectNativeInstanceTypeKey => ProjectNativeInstancePlannedClass
      fields_by_class = {} of ProjectNativeInstanceTypeKey => Array(ProjectNativeInstanceField)
      plan.planned_classes.each do |entry|
        fields = entry.klass.fields
        layout = entry.layout
        alignment = layout.alignment_bytes
        return if fields.empty? || !fields.all?(&.value_type.kind.int32?) ||
                  entry.klass.methods.any? { |method| method.name == "finalize" } ||
                  alignment == 0 || 8_u32 % alignment != 0 || layout.size_bytes > UInt64::MAX - 8_u64
        classes[entry.klass.type_key] = entry
        fields_by_class[entry.klass.type_key] = fields
      end

      instructions = plan.program.instructions
      roots = {} of Int32 => ProjectNativeInstanceClass
      origins = {} of Int32 => Int32
      last_use = {} of Int32 => Int32
      aliases = Hash(Int32, Int32).new(0)
      atomic = Set(Int32).new
      scalars = Set(Int32).new
      values = Set(Int32).new
      methods = plan.method_irs.to_set
      # The emitter emits the complete method catalog, including methods not
      # reached by the main instruction stream. None may escape this profile.
      methods.each do |ir|
        entry = classes[ir.method.owner]?
        fields = fields_by_class[ir.method.owner]?
        return unless entry && fields &&
                      ((ir.method.result_type.kind.int32? &&
                      ir.method.parameters.size == 1 && ir.method.parameters.first.value_type.kind.int32? &&
                      scalar_leaf?(ir, entry.klass, fields)) || forwarding_leaf?(ir))
      end

      instructions.each_with_index do |instruction, index|
        case instruction
        when ProjectNativeInstanceConstructInstruction
          id = instruction.logical_object_id
          entry = classes[instruction.klass.type_key]?
          return unless entry && entry.klass.same?(instruction.klass) &&
                        !roots.has_key?(id) && instruction.initial_values.all? { |value| value.is_a?(Int32) }
          roots[id] = instruction.klass
          last_use[id] = index
        when ProjectNativeInstanceAliasInstruction
          id = resolve(instruction.reference, roots, origins)
          return unless id
          aliases[id] += 1
          last_use[id] = index
        when ProjectNativeInstanceInt32LiteralInstruction
          return unless values.add?(instruction.result_id) && scalars.add?(instruction.result_id)
        when ProjectNativeInstanceInvocation
          id = resolve(instruction.receiver, roots, origins)
          return unless id && (klass = roots[id]?) && values.add?(instruction.result_id)
          if formal = instruction.method_ir.forwarded_reference_formal
            arg = instruction.argument.as?(ProjectNativeInstanceReference)
            arg_id = arg && resolve(arg, roots, origins)
            return unless arg_id && forwarding_call?(instruction, klass, roots[arg_id], methods, plan)
            # Both operands remain live through evaluation of the call. A
            # borrowed SSA result acquires no additional ownership.
            last_use[id] = index
            last_use[arg_id] = index
            origins[instruction.result_id] = formal.value_id == 0 ? id : arg_id
          else
            return unless scalar_call?(instruction, klass, methods, scalars) &&
                          scalars.add?(instruction.result_id)
            last_use[id] = index
          end
        when ProjectNativeInstanceJoinedThreadInstruction
          # A capture may be a proven forwarded result. Join completes
          # before the originating owner's last-use cleanup can run.
          call = instruction.invocation
          id = resolve(call.receiver, roots, origins)
          return unless instruction.getter_call.nil? && id && (klass = roots[id]?) &&
                        call.argument.is_a?(Int32) &&
                        scalar_call?(call, klass, methods, scalars)
          atomic << id
          last_use[id] = index
        when ProjectNativeInstanceCheckedAddInstruction
          return unless scalars.includes?(instruction.left_value_id) &&
                        scalars.includes?(instruction.right_value_id) &&
                        values.add?(instruction.result_id) && scalars.add?(instruction.result_id)
        when ProjectNativeInstancePutsInstruction
          return unless scalars.includes?(instruction.argument_value_id)
        else
          return
        end
      end

      drops = Array(Tuple(Int32, Int32)?).new(instructions.size, nil)
      last_use.each do |id, index|
        # A forwarded result always has a later consumer in this subset.
        # Fall back if a future instruction ends two owners at once.
        return if drops[index]
        drops[index] = {id, aliases[id]}
      end
      new(atomic, drops, roots.keys.to_set, origins)
    end

    # True for the exact construction whose address is published to the
    # joined worker. All other proven constructions have local ARC scope.
    def atomic?(logical_id : Int32) : Bool
      @atomic.includes?(logical_id)
    end

    # Yield the construction ID and its acquired local alias count after the
    # instruction completes. No mutable schedule storage escapes this object.
    def each_drop(index : Int32, & : Int32, Int32 ->) : Nil
      return unless index >= 0 && (drop = @drops[index]?)
      yield drop[0], drop[1]
    end

    # Resolve only references proved in this program's forward walk.
    def origin(reference : ProjectNativeInstanceReference) : Int32
      id = case reference
           when ProjectNativeInstanceRootRef
             reference.slot if @roots.includes?(reference.slot)
           when ProjectNativeInstanceResultRef
             @origins[reference.value_id]?
           end
      id || raise ProjectNativeInstanceEmissionPlanError.new("InvalidOwnership", "reference has no proven construction origin")
    end

    private def self.resolve(
      reference : ProjectNativeInstanceReference,
      roots : Hash(Int32, ProjectNativeInstanceClass),
      origins : Hash(Int32, Int32),
    ) : Int32?
      case reference
      when ProjectNativeInstanceRootRef
        reference.slot if roots.has_key?(reference.slot)
      when ProjectNativeInstanceResultRef
        origins[reference.value_id]?
      end
    end

    private def self.forwarding_leaf?(ir : ProjectNativeInstanceMethodIR) : Bool
      return false if ir.reference_tail || ir.allocation_count != 0
      formal = ir.forwarded_reference_formal
      return false unless formal && (formal.value_id == 0 || formal.value_id == 1)
      formals = ir.formals
      formals.size == 2 && formals[formal.value_id].same?(formal) &&
        formals.all? { |item| item.value_type.same_type?(ir.method.result_type) } &&
        ir.method.result_type.same_type?(ProjectNativeInstanceValueType.reference(ir.method.owner))
    end

    private def self.forwarding_call?(
      call : ProjectNativeInstanceInvocation,
      klass : ProjectNativeInstanceClass,
      argument_class : ProjectNativeInstanceClass,
      methods : Set(ProjectNativeInstanceMethodIR),
      plan : ProjectNativeInstanceEmissionPlan,
    ) : Bool
      ir = call.method_ir
      call.class == ProjectNativeInstanceInvocation && ir.class == ProjectNativeInstanceMethodIR &&
        methods.includes?(ir) && ir.method.owner.same_type?(klass.type_key) &&
        ir.method.owner.same_type?(argument_class.type_key) && forwarding_leaf?(ir) &&
        call.counter.nil? && call.argument_count == 1 && plan.invocation_root_slot(call.result_id).nil?
    end

    private def self.scalar_call?(
      call : ProjectNativeInstanceInvocation,
      klass : ProjectNativeInstanceClass,
      methods : Set(ProjectNativeInstanceMethodIR),
      scalars : Set(Int32),
    ) : Bool
      ir = call.method_ir
      method = ir.method
      return false unless call.class == ProjectNativeInstanceInvocation &&
                          ir.class == ProjectNativeInstanceMethodIR && methods.includes?(ir) &&
                          method.owner.same_type?(klass.type_key) && method.result_type.kind.int32? &&
                          method.parameters.size == 1 && method.parameters.first.value_type.kind.int32? &&
                          call.counter.nil? && call.argument_count == 1
      arg = call.argument
      return false unless arg.is_a?(Int32) ||
                          (arg.is_a?(ProjectNativeInstanceScalarRef) && scalars.includes?(arg.value_id))
      true
    end

    # Inspect the sealed body, including value flow. Calls, writes, allocations,
    # reference results and control flow cannot enter a scalar leaf.
    private def self.scalar_leaf?(
      ir : ProjectNativeInstanceMethodIR,
      klass : ProjectNativeInstanceClass,
      fields : Array(ProjectNativeInstanceField),
    ) : Bool
      return false if ir.reference_tail || ir.allocation_count != 0
      values = Set{1} # explicit Int32 argument; receiver is formal 0
      operations = ir.operations
      return false if operations.empty?
      operations.each_with_index do |op, index|
        case op.kind
        when .field_read?
          field = op.field
          id = op.result_id
          return false unless op.receiver_id == 0 && field && id && field.value_type.kind.int32? &&
                              field.owner.same_type?(klass.type_key) && fields[field.index]?.try(&.same?(field)) &&
                              values.add?(id)
        when .checked_add_int32?, .wrapping_add_int32?
          id = op.result_id
          left = op.left_id
          right = op.right_id
          return false unless id && left && right && values.includes?(left) && values.includes?(right) && values.add?(id)
        when .return_value?
          left = op.left_id
          return false unless index == operations.size - 1 && left && values.includes?(left) && op.return_choice.nil?
        else
          return false
        end
      end
      operations.last.kind.return_value?
    end
  end
end
