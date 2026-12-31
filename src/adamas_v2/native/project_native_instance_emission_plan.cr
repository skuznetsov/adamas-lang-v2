require "set"
require "./native_instance_runtime_facts"
require "./project_native_instance_layout"
require "../semantic/project_native_instance_program"

module AdamasV2
  class ProjectNativeInstanceEmissionPlanError < Exception
    getter code : String

    def initialize(@code : String, message : String)
      super(message)
    end
  end

  record ProjectNativeInstanceReferenceField,
    field : ProjectNativeInstanceField,
    offset_bytes : UInt64

  # One semantic owner paired with its program-local type number and the exact
  # TargetData layout measured for this runtime target.
  class ProjectNativeInstancePlannedClass
    getter klass : ProjectNativeInstanceClass
    getter class_id : Int32
    getter layout : ProjectNativeInstanceLayout

    private def initialize(@klass : ProjectNativeInstanceClass, @class_id : Int32, @layout : ProjectNativeInstanceLayout)
    end

    # Typed strong references in this exact emitted record. The fixed i32
    # header and the scalar carriers do not add edges to it.
    def reference_fields : Array(ProjectNativeInstanceReferenceField)
      offsets = @layout.field_offsets_bytes
      @klass.fields.compact_map do |field|
        if field.value_type.kind.reference?
          ProjectNativeInstanceReferenceField.new(field, offsets[field.index])
        end
      end
    end

    protected def self.issue(klass : ProjectNativeInstanceClass, class_id : Int32, layout : ProjectNativeInstanceLayout) : ProjectNativeInstancePlannedClass
      new(klass, class_id, layout)
    end
  end

  # Binds the source-issued operation stream to current target and collector
  # facts. It is a plan only: no allocation, linking, or execution occurs here.
  class ProjectNativeInstanceEmissionPlan
    getter program : ProjectNativeInstanceProgram
    getter runtime_facts : NativeInstanceRuntimeFacts
    @classes : Array(ProjectNativeInstancePlannedClass)
    @methods : Array(ProjectNativeInstanceMethodIR)
    @construction_slots : Hash(Int32, Int32)
    @invocation_slots : Hash(Int32, Tuple(Int32, Int32?))

    private def initialize(
      @program : ProjectNativeInstanceProgram,
      @runtime_facts : NativeInstanceRuntimeFacts,
      classes : Array(ProjectNativeInstancePlannedClass),
      methods : Array(ProjectNativeInstanceMethodIR),
    )
      @classes = classes.dup
      @methods = methods.dup
      @construction_slots = {} of Int32 => Int32
      @invocation_slots = {} of Int32 => Tuple(Int32, Int32?)
      # Each allocating instruction reserves its own root in execution order.
      # Earlier slots are the roots already populated at that boundary.
      next_slot = 0
      program.instructions.each do |instruction|
        case instruction
        when ProjectNativeInstanceConstructInstruction
          @construction_slots[instruction.logical_object_id] = next_slot
          next_slot += 1
        when ProjectNativeInstanceInvocation
          if instruction.method_ir.allocation_count > 0
            result_slot = instruction.method_ir.returned_allocation_index.try { |index| next_slot + index }
            @invocation_slots[instruction.result_id] = {next_slot, result_slot}
            next_slot += instruction.method_ir.root_slot_count
          end
        end
      end
      validate!
    end

    def self.build(
      program : ProjectNativeInstanceProgram,
      runtime_facts : NativeInstanceRuntimeFacts,
    ) : ProjectNativeInstanceEmissionPlan
      unless program.class == ProjectNativeInstanceProgram
        raise ProjectNativeInstanceEmissionPlanError.new("InvalidProgram", "instance emission requires an exact validated source program")
      end
      joined_thread = program.joined_thread
      foreign_retention = program.foreign_retention
      NativeInstanceRuntimeFacts.assert_issued_current!(runtime_facts) unless joined_thread || foreign_retention
      NativeInstanceRuntimeFacts.assert_joined_thread_supported!(runtime_facts) if joined_thread
      NativeInstanceRuntimeFacts.assert_foreign_retention_supported!(runtime_facts) if foreign_retention
      unless runtime_facts.root_table_storage == "module-static-pointer-table" &&
             runtime_facts.root_table_lifetime == "process" &&
             runtime_facts.store_before_may_collect? &&
             runtime_facts.reload_after_may_collect? &&
             runtime_facts.register_before_first_allocation? &&
             !runtime_facts.unregister_before_exit?
        raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedRootPolicy", "runtime facts do not authorize the static root-table policy")
      end

      classes = program.instance_classes.each_with_index.map do |klass, class_id|
        carriers = klass.fields.each_with_index.map do |field, index|
          unless field.owner.same_type?(klass.type_key) && field.index == index
            raise ProjectNativeInstanceEmissionPlanError.new("InvalidFieldOrder", "instance fields are not an ordered sequence owned by the exact class")
          end
          case field.value_type.kind
          when .int32?
            NativeInstanceFieldCarrier::Int32
          when .bool?
            NativeInstanceFieldCarrier::Bool
          when .reference?
            NativeInstanceFieldCarrier::Reference
          when .int32_array?
            NativeInstanceFieldCarrier::Int32Array
          else
            raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedFieldCarrier", "instance field carrier is outside the measured layout profile")
          end
        end.to_a
        array_lengths = klass.fields.compact_map { |field| field.value_type.array_length if field.value_type.kind.int32_array? }
        unless array_lengths.empty? || program.core_bindings.int32_array_source_for?(program.inventory)
          raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedFieldCarrier", "array fields differ from the pinned StaticArray source")
        end
        layout = ProjectNativeInstanceLayout.query(runtime_facts.target_facts, carriers, array_lengths)
        unless layout.target_key_sha256 == runtime_facts.target_key_sha256 &&
               layout.field_carriers == carriers && layout.array_lengths == array_lengths &&
               layout.field_offsets_bytes.size == klass.fields.size &&
               layout.field_alignment_bytes.size == klass.fields.size &&
               layout.size_bytes > 0_u64 && layout.alignment_bytes > 0_u32 &&
               layout.header_offset_bytes == 0_u64 && layout.header_alignment_bytes > 0_u32
          raise ProjectNativeInstanceEmissionPlanError.new("LayoutTargetMismatch", "instance record layout is incomplete or bound to another target")
        end
        ProjectNativeInstancePlannedClass.issue(klass, class_id.to_i32, layout)
      end.to_a

      new(program, runtime_facts, classes, methods_for(program))
    rescue error : NativeInstanceRuntimeFactsError | NativeTargetFactsError
      raise ProjectNativeInstanceEmissionPlanError.new("NativeFactsRejected", "target or runtime facts became stale or were not issued by their exact loaders")
    rescue error : ArgumentError | IndexError | OverflowError
      raise ProjectNativeInstanceEmissionPlanError.new("InvalidInstancePlan", "source program or measured instance layout failed plan validation")
    end

    def planned_classes : Array(ProjectNativeInstancePlannedClass)
      @classes.dup
    end

    def method_irs : Array(ProjectNativeInstanceMethodIR)
      @methods.dup
    end

    def root_slot_count : Int32
      @program.root_slot_count
    end

    def construction_root_slot(logical_id : Int32) : Int32
      @construction_slots[logical_id]
    end

    def invocation_root_slot(value_id : Int32) : Int32?
      @invocation_slots[value_id]?.try(&.[0])
    end

    # A static result can be anywhere in the invocation's contiguous range.
    # A runtime choice has no single result slot until the call returns.
    def invocation_result_root_slot(value_id : Int32) : Int32?
      @invocation_slots[value_id]?.try(&.[1])
    end

    def class_for(type_key : ProjectNativeInstanceTypeKey) : ProjectNativeInstancePlannedClass
      @classes.find { |entry| entry.klass.type_key.same_type?(type_key) } ||
        raise ProjectNativeInstanceEmissionPlanError.new("UnknownClass", "source operation refers to a class outside the exact program")
    end

    def method_symbol(ir : ProjectNativeInstanceMethodIR) : String
      unless ir.class == ProjectNativeInstanceMethodIR && ir.inventory.same?(@program.inventory)
        raise ProjectNativeInstanceEmissionPlanError.new("UnknownMethod", "method IR is outside the exact planned program inventory")
      end
      method_symbol(ir.method)
    end

    def method_symbol(method : ProjectNativeInstanceMethod) : String
      "instance_method_#{method_index!(method)}"
    end

    private def method_index!(method : ProjectNativeInstanceMethod) : Int32
      @program.method_index?(method) ||
        raise ProjectNativeInstanceEmissionPlanError.new("UnknownMethod", "method is outside the sealed program method catalog")
    end

    def bound_to?(program : ProjectNativeInstanceProgram, runtime_facts : NativeInstanceRuntimeFacts) : Bool
      @program.same?(program) && @runtime_facts.same?(runtime_facts)
    end

    # Verify ownership as well as cardinality. A permutation can otherwise
    # redirect a projected slot to a different allocation of the same size.
    def validate_root_slots! : Nil
      next_slot = 0
      @program.instructions.each do |instruction|
        slot = case instruction
               when ProjectNativeInstanceConstructInstruction
                 @construction_slots[instruction.logical_object_id]?
               when ProjectNativeInstanceInvocation
                 next if instruction.method_ir.allocation_count == 0
                 expected = instruction.method_ir.returned_allocation_index.try { |index| next_slot + index }
                 unless invocation_result_root_slot(instruction.result_id) == expected
                   raise ProjectNativeInstanceEmissionPlanError.new("InvalidRootSlots", "returned allocation does not own its result root")
                 end
                 invocation_root_slot(instruction.result_id)
               else
                 next
               end
        unless slot == next_slot
          raise ProjectNativeInstanceEmissionPlanError.new("InvalidRootSlots", "allocation does not own its root slot in execution order")
        end
        next_slot += instruction.is_a?(ProjectNativeInstanceInvocation) ? instruction.method_ir.root_slot_count : 1
      end
      # Each allocating instruction owns one range and one table entry.
      unless next_slot == root_slot_count && @construction_slots.size == @program.constructions.size &&
             @invocation_slots.size == @program.invocations.count { |call| call.method_ir.allocation_count > 0 }
        raise ProjectNativeInstanceEmissionPlanError.new("InvalidRootSlots", "root tables contain unexpected entries")
      end
    end

    def validate! : Nil
      raise ProjectNativeInstanceEmissionPlanError.new("InvalidProgram", "plan lost its exact program or runtime facts") unless @program.class == ProjectNativeInstanceProgram && @runtime_facts.class == NativeInstanceRuntimeFacts
      NativeInstanceRuntimeFacts.assert_issued_current!(@runtime_facts)
      unless @runtime_facts.allocation_effects == @runtime_facts.required_allocation_effects
        raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedAllocationEffects", "instance emission requires process roots with the selected slot lifetime, a null trap before initialization, and possible collector entry")
      end
      validate_root_slots!
      classes = @program.instance_classes
      unless @runtime_facts.target_facts.class == NativeTargetFacts &&
             @runtime_facts.target_facts.target_key_sha256 == @runtime_facts.target_key_sha256 &&
             @classes.size == classes.size &&
             @classes.each_with_index.all? do |entry, index|
               entry.class == ProjectNativeInstancePlannedClass &&
               entry.class_id == index &&
               entry.klass.type_key.same_type?(classes[index].type_key) &&
               entry.layout.target_key_sha256 == @runtime_facts.target_key_sha256
             end &&
             @methods == self.class.methods_for(@program)
        raise ProjectNativeInstanceEmissionPlanError.new("PlanBindingMismatch", "plan entries no longer match exact source owners or target facts")
      end

      if joined_thread = @program.joined_thread
        validate_joined_thread!(joined_thread)
      end
      if foreign_retention = @program.foreign_retention
        validate_foreign_retention!(foreign_retention)
      end

      @program.constructions.each do |construction|
        validate_initializer!(construction.initializer, class_for(construction.klass.type_key))
      end

      @methods.each do |ir|
        formals = ir.formals
        operations = ir.operations
        if tail = ir.reference_tail
          validate_reference_tail!(ir, tail)
          next
        end
        supported = if ir.allocation
                      validate_allocation_operations?(ir, operations, formals)
                    elsif ProjectNativeInstanceMethodIR.reference_field_result_signature?(ir.method)
                      operations.size == 2
                    elsif ir.method.result_type.kind.reference?
                      operations.size == 1
                    else
                      # Source and SSA are sealed by MethodIR. Keep the set
                      # of leaf effects supported by this ABI explicit.
                      operations.size >= (ir.int32_body? ? 1 : 3) && operations.all? do |op|
                        kind = op.kind
                        kind.field_if? || kind.field_else? || kind.field_end? ||
                          kind.field_read? || kind.field_write? || kind.int32_arithmetic? || kind.return_value? ||
                          kind.loop_start? || kind.loop_condition? || kind.loop_forever? || kind.loop_end? ||
                          kind.condition_test? || kind.jump? || kind.jump_label? ||
                          kind.local_read? || kind.local_write? || kind.constant_int32? ||
                          kind.array_read? || kind.array_write? ||
                          (kind.inner_call? && valid_inner_call?(ir, op))
                      end
                    end
        types = ir.method.physical_parameter_types
        valid_arity = formals.size == 2 || !ir.reference_getter_read.nil? ||
                      ((ir.allocation || ir.int32_body?) &&
                       types.all? { |type| type.kind.reference? || type.kind.int32? || (type.kind.bool? && ir.int32_body?) })
        unless valid_arity && formals.size == types.size && supported && operations.last.kind.return_value? &&
               formals.each_with_index.all? { |formal, i| formal.value_id == i && formal.value_type.same_type?(types[i]) }
          raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedMethodABI", "emission requires exact receiver-first formals and a supported instance method body")
        end
      end
    rescue error : NativeInstanceRuntimeFactsError
      raise ProjectNativeInstanceEmissionPlanError.new("NativeFactsRejected", "runtime facts became stale after plan issuance")
    end

    # The callee has the receiver of its caller, or the object in a field of it,
    # and no objects of its own. The emitter defines each method of the catalog.
    private def valid_inner_call?(ir : ProjectNativeInstanceMethodIR, op : ProjectNativeInstanceIROperation) : Bool
      return false unless (call = op.inner_call) && (target = call.callee.body?)
      parameters = target.method.parameters
      owner = ir.method.owner
      if op.kind.call_field?
        field = op.field
        return false unless field && field.owner.same_type?(owner) && field.value_type.kind.reference? && (owner = field.value_type.nominal_key)
      end
      op.receiver_id == 0 && target.inventory.same?(@program.inventory) && target.method.owner.same_type?(owner) &&
        target.allocation_count == 0 && target.reference_tail.nil? && !@program.method_index?(target.method).nil? &&
        target.method.result_type.scalar? && parameters.size == call.size && parameters.all?(&.value_type.scalar?)
    end

    private def validate_allocation_operations?(
      ir : ProjectNativeInstanceMethodIR,
      operations : Array(ProjectNativeInstanceIROperation),
      formals : Array(ProjectNativeInstanceIRFormal),
    ) : Bool
      next_id = formals.size
      receivers = {} of Int32 => ProjectNativeInstanceTypeKey
      returns_reference = ir.method.result_type.kind.reference?
      index = 0
      calls = 0
      constructed = 0
      factory_results = Set(Int32).new
      while index < operations.size - 1
        op = operations[index]
        if op.kind.allocate?
          id = op.result_id
          return false unless id == next_id && id && !receivers.has_key?(id)
          if operations.last.left_id == id
            return false unless ir.returned_local_allocation.try(&.same?(op)) && ir.returned_allocation_index == constructed
          end
          next_id += 1
          current_initializer = operations[index + 1]?.try(&.initializer) || raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedInitializer", "allocated object has no sealed field initialization")
          owner = current_initializer.klass.type_key
          validate_initializer!(current_initializer, class_for(owner))
          receivers[id] = owner
          constructed += 1
          current_initializer.field_writes.each do |write|
            index += 1
            init = operations[index]?
            return false unless init && init.kind.initialize_field? && init.receiver_id == id &&
                                init.field.try(&.same?(write.field)) && init.initializer.try(&.same?(current_initializer))
            type = write.field.value_type
            source_id = init.left_id
            if write.zero_fill?
              return false unless type.kind.int32_array? && init.initializer_scalar.nil? && source_id.nil?
            elsif write.value_id == 0
              # Initializer self is the fresh allocation, never the method receiver.
              return false unless type.kind.reference? && init.initializer_scalar.nil? && source_id == id
            elsif scalar = init.initializer_scalar
              return false unless source_id.nil? && (type.kind.int32? ? valid_scalar_argument?(scalar, formals) : type.kind.bool? && {0, 1}.includes?(scalar))
            else
              return false unless source_id && source_id > 0 && source_id != id
              if formal = formals[source_id]?
                return false unless formal.value_type.same_type?(type)
              else
                object = receivers[source_id]?
                return false unless object && type.same_type?(ProjectNativeInstanceValueType.reference(object))
              end
            end
          end
        elsif op.kind.call_int32?
          call = op.scalar_call
          owner = op.receiver_id.try { |id| receivers[id]? }
          return false unless op.result_id == next_id && owner &&
                              op.initializer_scalar.nil? && call && call.target.inventory.same?(@program.inventory) &&
                              call.argument_count.times.all? { |index| valid_scalar_argument?(call.argument_at(index), formals) } &&
                              (call.reference_id || call.argument_count == call.target.method.parameters.size) &&
                              (call.several.nil? || (call.projection.nil? && call.reference_id.nil? &&
                              (call.target.allocation || call.target.int32_body?))) &&
                              (target_index = @program.method_index?(call.target.method)) != nil
          if call.target.allocation
            # The caller reserves roots for the body that the catalog emits.
            return false unless call.projection.nil? && call.reference_id.nil? &&
                                target_index && @program.method_ir_at(target_index).root_slot_count == call.target.root_slot_count
          end
          if reference_id = call.reference_id
            store = call.target.local_reference_setter
            return false unless call.projection.nil? && store && (stored = store.field.value_type.nominal_key) &&
                                valid_stored_object?(reference_id, formals, receivers, stored, borrow: true) &&
                                call.target.method.owner.same_type?(owner) &&
                                store.field.owner.same_type?(owner) &&
                                @program.inventory.resolve_field(owner, store.field.name).try(&.same?(store.field))
            if choice = call.choice
              return false unless choice.then_id == reference_id
              return false unless valid_reference_choice?(choice, formals, receivers, stored, borrow: true)
            end
          elsif call.choice
            return false
          elsif call.target.reference_tail
            return false
          elsif projection = call.projection
            return false unless call.target.projected_scalar_read
            projection.each do |step|
              getter = step.target
              field = getter.reference_getter_read.try(&.field)
              return false unless getter.inventory.same?(@program.inventory) &&
                                  getter.method.owner.same_type?(owner) &&
                                  ProjectNativeInstanceMethodIR.reference_field_result_signature?(getter.method) &&
                                  field && @program.inventory.resolve_field(owner, field.name).try(&.same?(field)) &&
                                  field.value_type.same_type?(getter.method.result_type) &&
                                  (nominal = field.value_type.nominal_key) &&
                                  @program.method_index?(getter.method) != nil
              owner = nominal
            end
            return false unless owner.same_type?(call.target.method.owner)
          else
            return false unless call.target.method.owner.same_type?(owner)
          end
          next_id += 1
          calls += 1
        elsif op.kind.call_factory?
          owner = op.receiver_id.try { |id| receivers[id]? }
          return false unless op.result_id == next_id && owner && (call = op.factory_call) &&
                              valid_factory_call?(call, owner, formals, receivers)
          receivers[next_id] = owner
          factory_results << next_id
          next_id += 1
        else
          return false
        end
        index += 1
      end
      returned = operations.last
      return false unless returned.kind.return_value? && constructed > 0 && constructed == ir.allocation_count
      if returns_reference
        # Callers find the result among the first slots of the range, which
        # belong to the objects that this method constructs itself.
        if choice = returned.return_choice
          own = receivers.reject { |id, _| factory_results.includes?(id) }
          returned.left_id.nil? && ir.returned_allocation_index.nil? &&
            ir.returned_local_allocation.nil? && valid_reference_choice?(choice, formals, own, ir.method.owner, borrow: false)
        else
          id = returned.left_id
          !id.nil? && !factory_results.includes?(id) && receivers[id]?.try(&.same_type?(ir.method.owner)) == true
        end
      else
        calls > 0 && operations[-2].kind.call_int32? && operations[-2].scalar_call.try(&.reference_id).nil? && returned.left_id == next_id - 1
      end
    end

    # The caller reserves storage or roots for the body that the catalog emits.
    private def valid_factory_call?(
      call : ProjectNativeInstanceIRFactoryCall,
      owner : ProjectNativeInstanceTypeKey,
      formals : Array(ProjectNativeInstanceIRFormal),
      receivers : Hash(Int32, ProjectNativeInstanceTypeKey),
    ) : Bool
      target = call.target
      parameters = target.method.parameters
      return false unless target.inventory.same?(@program.inventory) && target.method.owner.same_type?(owner) &&
                          target.method.allocated_reference_signature? && (index = @program.method_index?(target.method))
      emitted = @program.method_ir_at(index)
      return false unless target.allocation_count > 0 && emitted.allocation_count == target.allocation_count &&
                          emitted.shared_root_offset == target.shared_root_offset &&
                          emitted.root_slot_count == target.root_slot_count && call.size == parameters.size
      call.each_with_index.all? do |argument, i|
        type = parameters[i].value_type
        id = argument.reference_id
        scalar = argument.scalar
        if nominal = type.nominal_key
          scalar.nil? && !id.nil? && valid_stored_object?(id, formals, receivers, nominal, borrow: true)
        else
          id.nil? && !scalar.nil? && valid_scalar_argument?(scalar, formals)
        end
      end
    end

    # The emitter takes a parameter's value by its position alone.
    private def valid_scalar_argument?(argument : ProjectNativeInstanceIRScalarArgument, formals : Array(ProjectNativeInstanceIRFormal)) : Bool
      case argument
      in Int32
        true
      in ProjectNativeInstanceIRFormal
        argument.value_type.kind.int32? && formals[argument.value_id]?.try(&.same?(argument)) == true
      in ProjectNativeInstanceIRComputedArgument
        valid_scalar_argument?(argument.left, formals) && valid_scalar_argument?(argument.right, formals)
      end
    end

    # A private object of the class, or with borrow a reference parameter.
    private def valid_stored_object?(
      id : Int32,
      formals : Array(ProjectNativeInstanceIRFormal),
      receivers : Hash(Int32, ProjectNativeInstanceTypeKey),
      owner : ProjectNativeInstanceTypeKey,
      *,
      borrow : Bool,
    ) : Bool
      return true if receivers[id]?.try(&.same_type?(owner))
      borrow && id > 0 && formals[id]?.try(&.value_type.same_type?(ProjectNativeInstanceValueType.reference(owner))) == true
    end

    private def valid_reference_choice?(
      choice : ProjectNativeInstanceIRReferenceChoice,
      formals : Array(ProjectNativeInstanceIRFormal),
      receivers : Hash(Int32, ProjectNativeInstanceTypeKey),
      owner : ProjectNativeInstanceTypeKey,
      *,
      borrow : Bool,
    ) : Bool
      valid = true
      choice.each_guard do |guard|
        formal = formals[guard.parameter_id]?
        valid = false unless guard.parameter_id > 0 && formal && formal.value_type.kind.int32? &&
                             valid_stored_object?(guard.then_id, formals, receivers, owner, borrow: borrow) &&
                             valid_stored_object?(guard.else_id, formals, receivers, owner, borrow: borrow)
        valid = false if guard.then_choice && guard.then_choice.not_nil!.then_id != guard.then_id
        valid = false if guard.else_choice && guard.else_choice.not_nil!.then_id != guard.else_id
        valid = false unless guard.comparison.authorized_for?(@program.inventory, ProjectNativeCoreBindingOperation::Int32GreaterThan)
      end
      valid
    end

    private def validate_initializer!(initializer : ProjectNativeInstanceInitializerIR, planned : ProjectNativeInstancePlannedClass) : Nil
      formals = initializer.formals
      writes = initializer.field_writes
      unless initializer.class == ProjectNativeInstanceInitializerIR &&
             initializer.inventory.same?(@program.inventory) &&
             ProjectNativeInstanceConstructInstruction.supported_initializer?(planned.klass, initializer) &&
             formals.size == initializer.method.parameters.size + 1 && writes.all? do |write|
               next write.field.value_type.kind.int32_array? if write.zero_fill?
               formal = write.value_id >= 0 ? formals[write.value_id]? : nil
               formal && formal.value_id == write.value_id && formal.value_type.same_type?(write.field.value_type)
             end
        raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedInitializer", "emission requires one exact ivar initializer per measured field")
      end
    end

    private def validate_reference_tail!(ir : ProjectNativeInstanceMethodIR, tail : ProjectNativeInstanceReferenceTail) : Nil
      formals = ir.formals
      parameters = ir.method.parameters
      expected_receiver = ProjectNativeInstanceValueType.reference(ir.method.owner)
      unless ir.inventory.same?(@program.inventory) && ir.method.result_type.kind.int32? &&
             ir.method.physical_parameter_types.size == 3 && parameters.size == 2 &&
             formals.size == 3 && formals.map(&.value_id) == [0, 1, 2] &&
             formals[0].value_type.same_type?(expected_receiver) &&
             formals[1].value_type.kind.reference? &&
             formals[2].value_type.kind.int32? &&
             parameters[0].value_type.same_type?(formals[1].value_type) &&
             parameters[1].value_type.kind.int32? &&
             ir.allocation.nil? && ir.operations.empty?
        raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedReferenceTailABI", "reference tail methods require receiver, exact reference, and Int32 formals with an Int32 result")
      end

      if store = tail.store
        field = store.field
        selected = @program.inventory.resolve_field(ir.method.owner, field.name)
        unless field.owner.same_type?(ir.method.owner) && selected.try(&.same?(field)) == true &&
               field.value_type.kind.reference? && field.value_type.same_type?(formals[1].value_type)
          raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedReferenceTailStore", "reference tail store must target the exact owner field and reference formal type")
        end
      end

      if call = tail.call
        target = call.target
        target_ir = @program.method_ir_at(method_index!(target))
        unless call.comparison.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32GreaterThan) &&
               call.decrement.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32WrappingSubtract) &&
               target_ir.reference_tail && target_ir.operations.empty? &&
               target.result_type.kind.int32? && target.parameters.size == 2 &&
               target.physical_parameter_types.size == 3 &&
               target.physical_parameter_types[0].same_type?(expected_receiver) &&
               target.parameters[0].value_type.same_type?(formals[1].value_type) &&
               target.parameters[1].value_type.kind.int32?
          raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedReferenceTailTarget", "tail call target must have the exact receiver, reference, counter, and Int32 result ABI")
        end
      end
    end

    private def validate_joined_thread!(instruction : ProjectNativeInstanceJoinedThreadInstruction) : Nil
      unless @program.instructions.any?(&.same?(instruction))
        raise ProjectNativeInstanceEmissionPlanError.new("InvalidJoinedThread", "joined-thread instruction is outside the exact source program")
      end

      invocation = instruction.invocation
      receiver = invocation.receiver
      capture = instruction.capture
      roots, results = ProjectNativeInstanceJoinedThreadSource.capture_prefix(@program.instructions)
      unless invocation.class == ProjectNativeInstanceInvocation &&
             invocation.argument.is_a?(Int32) && invocation.method_ir.inventory.same?(@program.inventory) &&
             ProjectNativeInstanceJoinedThreadSource.capture_compatible?(capture.receiver, capture.method_ir.method.owner, roots, results) &&
             capture.method_ir.inventory.same?(@program.inventory)
        raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedJoinedThreadCall", "worker requires a validated main receiver and exact source methods")
      end
      if getter_call = instruction.getter_call
        unless getter_call.result_id == 0 && invocation.result_id == 1 &&
               receiver == ProjectNativeInstanceResultRef.new(0) &&
               getter_call.direct_reference_getter?
          raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedJoinedThreadGetter", "worker requires one direct read-only reference getter")
        end
        class_for(getter_call.method_ir.method.owner)
      elsif invocation.result_id != 0
        raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedJoinedThreadCall", "scalar worker requires result ID zero")
      end
      klass = class_for(invocation.method_ir.method.owner).klass
      unless ProjectNativeInstanceJoinedThreadSource.worker_compatible?(invocation, klass)
        raise ProjectNativeInstanceEmissionPlanError.new("UnsupportedJoinedThreadCall", "worker requires an immutable scalar method")
      end
      nil
    end

    private def validate_foreign_retention!(instruction : ProjectNativeInstanceForeignRetentionInstruction) : Nil
      unless @program.instructions.any?(&.same?(instruction))
        raise ProjectNativeInstanceEmissionPlanError.new("InvalidForeignRetention", "foreign-retention instruction is outside the exact source program")
      end
      unless @construction_slots.has_key?(instruction.borrowed.slot) && @construction_slots.has_key?(instruction.retained.slot)
        raise ProjectNativeInstanceEmissionPlanError.new("InvalidForeignRetentionRoots", "foreign retention must reference two existing construction roots")
      end
    end

    protected def self.methods_for(program : ProjectNativeInstanceProgram) : Array(ProjectNativeInstanceMethodIR)
      methods = program.method_irs
      unless methods.all? { |ir| ir.class == ProjectNativeInstanceMethodIR && ir.inventory.same?(program.inventory) }
        raise ProjectNativeInstanceEmissionPlanError.new("ForeignMethodIR", "receiver call method IR belongs to another source inventory")
      end
      unless methods.uniq { |ir| ir.method.declaration.source_ref }.size == methods.size
        raise ProjectNativeInstanceEmissionPlanError.new("DuplicateMethodIR", "sealed program method catalog contains duplicate source methods")
      end
      methods
    end
  end
end
