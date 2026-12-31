require "set"
require "./project_native_instance_inventory"
require "./project_native_instance_initializer_ir"
require "./project_native_instance_link_states"
require "../native/project_native_core_bindings"

module AdamasV2
  enum ProjectNativeInstanceIROperationKind
    FieldRead
    CheckedAddInt32
    WrappingAddInt32
    ReturnValue
    WrappingSubtractInt32
    Allocate
    InitializeField
    CallInt32
    FieldWrite
    FieldIf
    FieldElse
    FieldEnd
    CallFactory
    ConstantInt32
    LocalRead
    LocalWrite
    LoopStart
    LoopCondition
    LoopForever
    LoopEnd
    ConditionTest
    Jump
    JumpLabel
    ArrayRead
    ArrayWrite
    CheckedSubtractInt32
    CheckedMultiplyInt32
    WrappingMultiplyInt32
    FloorDivideInt32
    FloorModuloInt32
    BitwiseAndInt32
    BitwiseOrInt32
    BitwiseXorInt32
    ShiftLeftInt32
    ShiftRightInt32
    CallSelf
    CallField

    # A call of another Int32 method, on the receiver of this method or on the
    # object in one of its fields.
    def inner_call? : Bool
      call_self? || call_field?
    end

    # One operation on two Int32 values that has an Int32 result.
    def int32_arithmetic? : Bool
      checked_add_int32? || wrapping_add_int32? || wrapping_subtract_int32? ||
        checked_subtract_int32? || checked_multiply_int32? || wrapping_multiply_int32? ||
        floor_divide_int32? || floor_modulo_int32? ||
        bitwise_and_int32? || bitwise_or_int32? || bitwise_xor_int32? ||
        shift_left_int32? || shift_right_int32?
    end
  end

  # Formal IDs are stable within one method IR: receiver is ID 0, then
  # explicit source parameters in declaration order.
  class ProjectNativeInstanceIRFormal
    getter value_id : Int32
    getter value_type : ProjectNativeInstanceValueType
    getter parameter : ProjectNativeInstanceParameter?

    protected def initialize(@value_id : Int32, @value_type : ProjectNativeInstanceValueType, @parameter : ProjectNativeInstanceParameter?)
    end

    protected def self.issue(value_id : Int32, value_type : ProjectNativeInstanceValueType, parameter : ProjectNativeInstanceParameter?) : ProjectNativeInstanceIRFormal
      new(value_id, value_type, parameter)
    end
  end

  # Strong edges in a single caller's SSA namespace. The holder, field
  # declaration and referenced value are all exact, even through local aliases.
  alias ProjectNativeInstanceLocalLinks = Hash(Tuple(Int32, ProjectNativeInstanceField), Int32)

  record ProjectNativeInstanceIRProjection,
    target : ProjectNativeInstanceMethodIR,
    argument : Int32?,
    source : ProjectHirNodeHandle

  # A nonempty, source-ordered receiver path. A repeated getter or holder
  # represents another read, even when a cycle revisits the same object.
  struct ProjectNativeInstanceIRProjectionPath
    include Indexable(ProjectNativeInstanceIRProjection)

    def initialize(steps : Array(ProjectNativeInstanceIRProjection))
      raise ArgumentError.new("projection path must not be empty") if steps.empty?
      @steps = steps.dup
    end

    def size : Int32
      @steps.size
    end

    def unsafe_fetch(index : Int) : ProjectNativeInstanceIRProjection
      @steps.unsafe_fetch(index)
    end
  end

  # Arms always follow the positive comparison, including for unless. Each
  # carries its original source and the first reference in that ordering.
  class ProjectNativeInstanceIRReferenceChoice
    getter parameter_id : Int32
    getter else_id : Int32
    getter comparison : ProjectNativeCoreBinding
    getter condition : ProjectHirNodeHandle
    getter then_call : ProjectHirNodeHandle
    getter else_call : ProjectHirNodeHandle
    getter threshold : Int32
    getter then_id : Int32
    getter then_choice : ProjectNativeInstanceIRReferenceChoice?
    getter else_choice : ProjectNativeInstanceIRReferenceChoice?

    def initialize(
      @parameter_id : Int32,
      @else_id : Int32,
      @comparison : ProjectNativeCoreBinding,
      @condition : ProjectHirNodeHandle,
      @then_call : ProjectHirNodeHandle,
      @else_call : ProjectHirNodeHandle,
      @threshold : Int32,
      @then_id : Int32,
      @then_choice : ProjectNativeInstanceIRReferenceChoice? = nil,
      @else_choice : ProjectNativeInstanceIRReferenceChoice? = nil,
    )
    end

    def each_guard(& : ProjectNativeInstanceIRReferenceChoice ->) : Nil
      pending = [self] of ProjectNativeInstanceIRReferenceChoice
      until pending.empty?
        guard = pending.pop
        yield guard
        pending << guard.else_choice.not_nil! if guard.else_choice
        pending << guard.then_choice.not_nil! if guard.then_choice
      end
    end
  end

  # One integer operation on literals and Int32 parameters of the calling
  # method. It belongs to a call or a constructor and runs just before it.
  record ProjectNativeInstanceIRComputedArgument,
    left : Int32 | ProjectNativeInstanceIRFormal,
    right : Int32 | ProjectNativeInstanceIRFormal,
    core_binding : ProjectNativeCoreBinding,
    source : ProjectHirNodeHandle do
    def kind : ProjectNativeInstanceIROperationKind
      ProjectNativeInstanceIROperation.int32_kind(core_binding)
    end
  end

  alias ProjectNativeInstanceIRScalarArgument = Int32 | ProjectNativeInstanceIRFormal | ProjectNativeInstanceIRComputedArgument

  # The scalar arguments of one call in source order.
  struct ProjectNativeInstanceIRScalarArguments
    include Indexable(ProjectNativeInstanceIRScalarArgument)

    def initialize(arguments : Array(ProjectNativeInstanceIRScalarArgument))
      @arguments = arguments.dup
    end

    def size : Int32
      @arguments.size
    end

    def unsafe_fetch(index : Int) : ProjectNativeInstanceIRScalarArgument
      @arguments.unsafe_fetch(index)
    end
  end

  # `several` lists the arguments unless there is exactly one. `argument` is
  # the first of them, or nil in a call without arguments.
  record ProjectNativeInstanceIRCall,
    target : ProjectNativeInstanceMethodIR,
    argument : ProjectNativeInstanceIRScalarArgument?,
    projection : ProjectNativeInstanceIRProjectionPath? = nil,
    reference_id : Int32? = nil,
    choice : ProjectNativeInstanceIRReferenceChoice? = nil,
    several : ProjectNativeInstanceIRScalarArguments? = nil do
    def argument_count : Int32
      several.try(&.size) || 1
    end

    def argument_at(index : Int32) : ProjectNativeInstanceIRScalarArgument
      return several.not_nil![index] if several
      raise IndexError.new unless index == 0
      argument || raise IndexError.new
    end
  end

  # Either the ID of an object or reference parameter of the calling method,
  # or a scalar.
  record ProjectNativeInstanceIRFactoryArgument,
    reference_id : Int32?,
    scalar : ProjectNativeInstanceIRScalarArgument? = nil

  # The callee returns a new object of its own class, which the calling
  # method then owns like the objects it constructs.
  struct ProjectNativeInstanceIRFactoryCall
    include Indexable(ProjectNativeInstanceIRFactoryArgument)

    getter target : ProjectNativeInstanceMethodIR

    def initialize(@target : ProjectNativeInstanceMethodIR, arguments : Array(ProjectNativeInstanceIRFactoryArgument))
      @arguments = arguments.dup
    end

    def size : Int32
      @arguments.size
    end

    def unsafe_fetch(index : Int) : ProjectNativeInstanceIRFactoryArgument
      @arguments.unsafe_fetch(index)
    end
  end

  # An Int32 method that another one calls. In a recursive call the body of the
  # called method is not complete yet, so its lowering adds the body at the end.
  class ProjectNativeInstanceIRCallee
    getter method : ProjectNativeInstanceMethod
    getter? body : ProjectNativeInstanceMethodIR?

    def initialize(@method : ProjectNativeInstanceMethod)
    end

    def initialize(body : ProjectNativeInstanceMethodIR)
      @method = body.method
      @body = body
    end

    def body : ProjectNativeInstanceMethodIR
      @body || raise ArgumentError.new("the called method has no complete body")
    end

    protected def complete(body : ProjectNativeInstanceMethodIR) : Nil
      unless @body.nil? && body.method.same?(@method) && body.int32_body? && body.allocation_count == 0
        raise ArgumentError.new("the body belongs to another call")
      end
      @body = body
    end
  end

  # A call of an Int32 method that creates no objects, from another one. The
  # arguments are value IDs of the calling method.
  struct ProjectNativeInstanceIRInnerCall
    include Indexable(Int32)

    getter callee : ProjectNativeInstanceIRCallee

    def initialize(@callee : ProjectNativeInstanceIRCallee, arguments : Array(Int32))
      @arguments = arguments.dup
    end

    def target : ProjectNativeInstanceMethodIR
      @callee.body
    end

    def size : Int32
      @arguments.size
    end

    def unsafe_fetch(index : Int) : Int32
      @arguments.unsafe_fetch(index)
    end
  end

  record ProjectNativeInstanceReferenceStore,
    field : ProjectNativeInstanceField,
    source : ProjectHirNodeHandle

  record ProjectNativeInstanceReferenceTailCall,
    target : ProjectNativeInstanceMethod,
    source : ProjectHirNodeHandle,
    comparison : ProjectNativeCoreBinding,
    decrement : ProjectNativeCoreBinding

  # One optional receiver-field store, then a terminal literal or a guarded
  # tail call. Recursive targets refer to declarations, not nested IR objects.
  record ProjectNativeInstanceReferenceTail,
    base_value : Int32,
    base_source : ProjectHirNodeHandle,
    store : ProjectNativeInstanceReferenceStore?,
    call : ProjectNativeInstanceReferenceTailCall?

  class ProjectNativeInstanceIROperation
    getter kind : ProjectNativeInstanceIROperationKind
    getter result_id : Int32?
    getter receiver_id : Int32?
    getter left_id : Int32?
    getter right_id : Int32?
    getter field : ProjectNativeInstanceField?
    getter core_binding : ProjectNativeCoreBinding?
    getter source : ProjectHirNodeHandle
    getter initializer : ProjectNativeInstanceInitializerIR?
    getter scalar_call : ProjectNativeInstanceIRCall?
    # An Int32 field takes this value instead of the one that left_id names.
    getter initializer_scalar : Int32 | ProjectNativeInstanceIRComputedArgument | Nil
    getter return_choice : ProjectNativeInstanceIRReferenceChoice?
    getter factory_call : ProjectNativeInstanceIRFactoryCall?
    # An Int32 local of an Int32 method.
    getter local_slot : Int32?
    getter literal : Int32?
    # The label that a condition test jumps to, or that this operation places.
    getter label : Int32?
    # The comparison result that makes a condition test jump. The branch and
    # loop conditions use false, and true if the source negates them.
    getter? jump_if : Bool
    getter inner_call : ProjectNativeInstanceIRInnerCall?

    protected def initialize(
      @kind : ProjectNativeInstanceIROperationKind,
      @result_id : Int32?,
      @receiver_id : Int32?,
      @left_id : Int32?,
      @right_id : Int32?,
      @field : ProjectNativeInstanceField?,
      @core_binding : ProjectNativeCoreBinding?,
      @source : ProjectHirNodeHandle,
      @initializer : ProjectNativeInstanceInitializerIR? = nil,
      @scalar_call : ProjectNativeInstanceIRCall? = nil,
      @initializer_scalar : Int32 | ProjectNativeInstanceIRComputedArgument | Nil = nil,
      @return_choice : ProjectNativeInstanceIRReferenceChoice? = nil,
      @factory_call : ProjectNativeInstanceIRFactoryCall? = nil,
      @local_slot : Int32? = nil,
      @literal : Int32? = nil,
      @label : Int32? = nil,
      @jump_if : Bool = false,
      @inner_call : ProjectNativeInstanceIRInnerCall? = nil,
    )
    end

    protected def self.field_read(result_id : Int32, field : ProjectNativeInstanceField, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::FieldRead, result_id, 0, nil, nil, field, nil, source)
    end

    protected def self.field_write(value_id : Int32, field : ProjectNativeInstanceField, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::FieldWrite, nil, 0, value_id, nil, field, nil, source)
    end

    protected def self.field_if(left_id : Int32, right_id : Int32?, binding : ProjectNativeCoreBinding, source : ProjectHirNodeHandle, jump_if : Bool = false) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::FieldIf, nil, nil, left_id, right_id, nil, binding, source, jump_if: jump_if)
    end

    protected def self.field_marker(kind : ProjectNativeInstanceIROperationKind, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      raise ArgumentError.new("invalid field marker") unless kind.field_else? || kind.field_end?
      new(kind, nil, nil, nil, nil, nil, nil, source)
    end

    protected def self.loop_marker(kind : ProjectNativeInstanceIROperationKind, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      raise ArgumentError.new("invalid loop marker") unless kind.loop_start? || kind.loop_forever? || kind.loop_end?
      new(kind, nil, nil, nil, nil, nil, nil, source)
    end

    protected def self.loop_condition(left_id : Int32, right_id : Int32, binding : ProjectNativeCoreBinding, source : ProjectHirNodeHandle, jump_if : Bool = false) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::LoopCondition, nil, nil, left_id, right_id, nil, binding, source, jump_if: jump_if)
    end

    protected def self.condition_test(left_id : Int32, right_id : Int32, binding : ProjectNativeCoreBinding, source : ProjectHirNodeHandle, jump_if : Bool, label : Int32) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::ConditionTest, nil, nil, left_id, right_id, nil, binding, source, label: label, jump_if: jump_if)
    end

    protected def self.jump(label : Int32, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::Jump, nil, nil, nil, nil, nil, nil, source, label: label)
    end

    protected def self.jump_label(label : Int32, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::JumpLabel, nil, nil, nil, nil, nil, nil, source, label: label)
    end

    protected def self.local_read(result_id : Int32, slot : Int32, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::LocalRead, result_id, nil, nil, nil, nil, nil, source, local_slot: slot)
    end

    protected def self.local_write(slot : Int32, value_id : Int32, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::LocalWrite, nil, nil, value_id, nil, nil, nil, source, local_slot: slot)
    end

    protected def self.array_read(result_id : Int32, index_id : Int32, field : ProjectNativeInstanceField, binding : ProjectNativeCoreBinding, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::ArrayRead, result_id, 0, index_id, nil, field, binding, source)
    end

    protected def self.array_write(index_id : Int32, value_id : Int32, field : ProjectNativeInstanceField, binding : ProjectNativeCoreBinding, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::ArrayWrite, nil, 0, index_id, value_id, field, binding, source)
    end

    protected def self.constant_int32(result_id : Int32, literal : Int32, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::ConstantInt32, result_id, nil, nil, nil, nil, nil, source, literal: literal)
    end

    protected def self.binary_int32(result_id : Int32, left_id : Int32, right_id : Int32, binding : ProjectNativeCoreBinding, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(int32_kind(binding), result_id, nil, left_id, right_id, nil, binding, source)
    end

    def self.int32_kind(binding : ProjectNativeCoreBinding) : ProjectNativeInstanceIROperationKind
      case binding.operation
      when .int32_checked_add?
        ProjectNativeInstanceIROperationKind::CheckedAddInt32
      when .int32_wrapping_add?
        ProjectNativeInstanceIROperationKind::WrappingAddInt32
      when .int32_wrapping_subtract?
        ProjectNativeInstanceIROperationKind::WrappingSubtractInt32
      when .int32_checked_subtract?, .int32_negate?
        ProjectNativeInstanceIROperationKind::CheckedSubtractInt32
      when .int32_checked_multiply?
        ProjectNativeInstanceIROperationKind::CheckedMultiplyInt32
      when .int32_wrapping_multiply?
        ProjectNativeInstanceIROperationKind::WrappingMultiplyInt32
      when .int32_floor_divide?
        ProjectNativeInstanceIROperationKind::FloorDivideInt32
      when .int32_floor_modulo?
        ProjectNativeInstanceIROperationKind::FloorModuloInt32
      when .int32_bitwise_and?
        ProjectNativeInstanceIROperationKind::BitwiseAndInt32
      when .int32_bitwise_or?
        ProjectNativeInstanceIROperationKind::BitwiseOrInt32
      when .int32_bitwise_xor?, .int32_complement?
        ProjectNativeInstanceIROperationKind::BitwiseXorInt32
      when .int32_shift_left?
        ProjectNativeInstanceIROperationKind::ShiftLeftInt32
      when .int32_shift_right?
        ProjectNativeInstanceIROperationKind::ShiftRightInt32
      else
        raise ArgumentError.new("integer operation has no supported native instance binding")
      end
    end

    protected def self.return_value(value_id : Int32, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::ReturnValue, nil, nil, value_id, nil, nil, nil, source)
    end

    protected def self.return_choice(choice : ProjectNativeInstanceIRReferenceChoice, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::ReturnValue, nil, nil, nil, nil, nil, nil, source, return_choice: choice)
    end

    protected def self.allocate_instance(result_id : Int32, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::Allocate, result_id, nil, nil, nil, nil, nil, source)
    end

    protected def self.initialize_field(receiver_id : Int32, value_id : Int32?, initializer : ProjectNativeInstanceInitializerIR, write : ProjectNativeInstanceFieldWrite, initializer_scalar : Int32 | ProjectNativeInstanceIRComputedArgument | Nil = nil) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::InitializeField, nil, receiver_id, value_id, nil, write.field, nil, write.source, initializer, initializer_scalar: initializer_scalar)
    end

    protected def self.call_int32(result_id : Int32, receiver_id : Int32, call : ProjectNativeInstanceIRCall, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::CallInt32, result_id, receiver_id, nil, nil, nil, nil, source, scalar_call: call)
    end

    protected def self.call_factory(result_id : Int32, receiver_id : Int32, call : ProjectNativeInstanceIRFactoryCall, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::CallFactory, result_id, receiver_id, nil, nil, nil, nil, source, factory_call: call)
    end

    protected def self.call_self(result_id : Int32, call : ProjectNativeInstanceIRInnerCall, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::CallSelf, result_id, 0, nil, nil, nil, nil, source, inner_call: call)
    end

    protected def self.call_field(result_id : Int32, field : ProjectNativeInstanceField, call : ProjectNativeInstanceIRInnerCall, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::CallField, result_id, 0, nil, nil, field, nil, source, inner_call: call)
    end

    # The method that this operation calls with the sealed operands. A
    # recursive call has none until the called method is complete.
    def call_target? : ProjectNativeInstanceMethodIR?
      if call = inner_call
        call.callee.body?
      else
        (scalar_call || factory_call).try(&.target)
      end
    end
  end

  class ProjectNativeInstanceMethodIR
    # Each level of nested factories can double the objects of the level below,
    # so the depth limit alone does not bound them.
    MAX_NESTED_FACTORY_OBJECTS = 1024

    getter inventory : ProjectNativeInstanceInventory
    getter method : ProjectNativeInstanceMethod
    getter reference_tail : ProjectNativeInstanceReferenceTail?
    getter allocation_count : Int32
    # Own allocations first, then the objects of each factory call, which stay
    # live, then one range shared by all scalar calls. They run one after
    # another, so the widest callee bounds the shared range.
    getter root_slot_count : Int32
    # Start of that shared range. A factory keeps every slot before it live
    # after it returns: its own objects and those of the factories it called.
    getter shared_root_offset : Int32
    # Methods on the longest call path from here, itself included. A method
    # that has no objects and makes no calls does not count. Nor does a
    # recursive call.
    getter call_depth : Int32
    # Such a body has its own lowering and takes any number of Int32 values. It
    # can read and write a field any number of times, so one pass over its
    # operations is not its access order.
    getter? int32_body : Bool = false
    getter returned_local_allocation : ProjectNativeInstanceIROperation?
    getter returned_allocation_index : Int32?
    @formals : Array(ProjectNativeInstanceIRFormal)
    @operations : Array(ProjectNativeInstanceIROperation)

    private def initialize(
      @inventory : ProjectNativeInstanceInventory,
      @method : ProjectNativeInstanceMethod,
      formals : Array(ProjectNativeInstanceIRFormal),
      operations : Array(ProjectNativeInstanceIROperation),
      @reference_tail : ProjectNativeInstanceReferenceTail? = nil,
    )
      @formals = formals.dup
      @operations = operations.dup
      # Calls and constructors share SSA IDs. Only allocations consume roots.
      returned = @operations.last?
      if @method.allocated_reference_signature? && returned && returned.kind.return_value?
        result = returned.left_id
      end
      @allocation_count = 0
      @operations.each do |op|
        next unless op.kind.allocate?
        if result && op.result_id == result
          @returned_local_allocation = op
          @returned_allocation_index = @allocation_count
        end
        @allocation_count += 1
      end
      # The objects of a factory stay rooted for the rest of this method. The
      # slots of its nested calls are free again when the factory returns.
      @shared_root_offset = @allocation_count
      @root_slot_count = 0
      @operations.each do |op|
        next unless factory = op.factory_call
        @root_slot_count = Math.max(@root_slot_count, @shared_root_offset + factory.target.root_slot_count)
        @shared_root_offset += factory.target.shared_root_offset
      end
      nested = @operations.max_of? { |op| op.scalar_call.try(&.target.root_slot_count) || 0 } || 0
      @root_slot_count = Math.max(@root_slot_count, @shared_root_offset + nested)
      nested_calls = @operations.max_of? { |op| op.call_target?.try(&.call_depth) || -1 } || -1
      @call_depth = @allocation_count == 0 && nested_calls < 0 ? 0 : 1 + Math.max(nested_calls, 0)
      validate!
    end

    protected def self.issue(
      inventory : ProjectNativeInstanceInventory,
      method : ProjectNativeInstanceMethod,
      formals : Array(ProjectNativeInstanceIRFormal),
      operations : Array(ProjectNativeInstanceIROperation),
      reference_tail : ProjectNativeInstanceReferenceTail? = nil,
    ) : ProjectNativeInstanceMethodIR
      new(inventory, method, formals, operations, reference_tail)
    end

    # Objects that the factories called from this method leave to it.
    def nested_factory_objects : Int32
      @shared_root_offset - @allocation_count
    end

    def formals : Array(ProjectNativeInstanceIRFormal)
      @formals.dup
    end

    def operations : Array(ProjectNativeInstanceIROperation)
      @operations.dup
    end

    def return_choice : ProjectNativeInstanceIRReferenceChoice?
      @operations.last?.try(&.return_choice)
    end

    # Inspect the sealed operations in place. Constructor results and methods
    # that can write fields have different effects from these two shapes.
    def reference_getter_read : ProjectNativeInstanceIROperation?
      return unless @operations.size == 2 && @method.result_type.kind.reference? && !@reference_tail
      read, returned = @operations
      field = read.field
      return unless read.kind.field_read? && read.receiver_id == 0 && read.result_id && field &&
                    field.owner.same_type?(@method.owner) && field.value_type.same_type?(@method.result_type) &&
                    returned.kind.return_value? && returned.left_id == read.result_id
      read
    end

    # The only field read of a method that computes one Int32 from it. The
    # optimizer counts exactly one access for each call of such a method.
    def projected_scalar_read : ProjectNativeInstanceIROperation?
      return unless @method.result_type.kind.int32? && !@reference_tail
      read : ProjectNativeInstanceIROperation? = nil
      @operations.each_with_index do |op, index|
        if op.kind.field_read?
          return unless read.nil? && op.receiver_id == 0 && op.field.try(&.value_type.kind.int32?)
          read = op
        elsif op.kind.return_value?
          return unless index == @operations.size - 1
        else
          return unless op.kind.int32_arithmetic? || op.kind.constant_int32?
        end
      end
      read
    end

    # Only a literal-returning tail with one exact strong field store can
    # update the caller's local link map. Recursive tails cannot be summarized.
    def local_reference_setter : ProjectNativeInstanceReferenceStore?
      tail = @reference_tail
      return unless tail && !tail.call && @operations.empty? && self.class.reference_int32_signature?(@method)
      store = tail.store
      return unless store && store.field.owner.same_type?(@method.owner) &&
                    store.field.value_type.kind.reference? &&
                    @method.parameters[0].value_type.same_type?(store.field.value_type) &&
                    @inventory.resolve_field(@method.owner, store.field.name).try(&.same?(store.field))
      store
    end

    # Crystal counts a computed negative index from the end. In Adamas source
    # it is out of bounds.
    def negative_index? : Bool
      unit = @method.body.source_ref.unit_key
      origin = @inventory.bridge.source_origins.origin_for(unit) || raise ArgumentError.new("method has no sealed source")
      origin.tree.language_profile.crystal?
    end

    def allocations : Array(ProjectNativeInstanceIROperation)
      @operations.select(&.kind.allocate?)
    end

    # Allocating methods always start with their first constructor.
    def allocation : ProjectNativeInstanceIROperation?
      operation = @operations.first?
      operation if operation && operation.kind.allocate?
    end

    def field_initialization : ProjectNativeInstanceIROperation?
      operation = @operations[1]?
      operation if operation && operation.kind.initialize_field?
    end

    # The sealed allocation may initialize several fields, including self.
    def returned_allocation : ProjectNativeInstanceIROperation?
      return unless @operations.size >= 3 && (object = allocation) &&
                    @method.allocated_reference_signature?
      returned = @operations.last
      return unless returned.kind.return_value? && returned.left_id == object.result_id
      (1...(@operations.size - 1)).each do |index|
        op = @operations[index]
        return unless op.kind.initialize_field? && op.receiver_id == object.result_id
      end
      object
    end

    # Sites of one method can create different classes. The sealed initializer
    # right after an allocation names the exact class of that site.
    def each_allocation(& : ProjectNativeInstanceIROperation, ProjectNativeInstanceClass ->) : Nil
      @operations.each_with_index do |op, index|
        next unless op.kind.allocate?
        klass = @operations[index + 1]?.try(&.initializer).try(&.klass)
        yield op, klass || raise ArgumentError.new("allocation has no sealed initializer")
      end
    end

    def allocation_initialization(object : ProjectNativeInstanceIROperation) : ProjectNativeInstanceIROperation?
      return unless object.kind.allocate? && @operations.any? { |op| op.same?(object) }
      @operations.find { |op| op.kind.initialize_field? && op.receiver_id == object.result_id }
    end

    # validate_reference_return! binds the sole return operand to the exact
    # source formal. Keep that distinction even if both inputs alias.
    def forwarded_reference_formal : ProjectNativeInstanceIRFormal?
      return unless @operations.size == 1 && @operations.first.kind.return_value? &&
                    self.class.reference_forwarding_signature?(@method)
      @formals[@operations.first.left_id.not_nil!]
    end

    def accepts_computed_arguments? : Bool
      !returned_local_allocation.nil? || !return_choice.nil? || !forwarded_reference_formal.nil?
    end

    protected def self.scalar_signature?(method : ProjectNativeInstanceMethod) : Bool
      parameters = method.parameters
      method.result_type.scalar? &&
        parameters.all? { |parameter| parameter.value_type.scalar? && !parameter.instance_variable }
    end

    protected def self.reference_forwarding_signature?(method : ProjectNativeInstanceMethod) : Bool
      owner_type = ProjectNativeInstanceValueType.reference(method.owner)
      parameters = method.parameters
      method.result_type.same_type?(owner_type) && parameters.size == 1 &&
        !parameters.first.instance_variable && parameters.first.value_type.same_type?(owner_type)
    end

    # A getter takes nothing, or one Int32 that it does not use.
    protected def self.reference_field_result_signature?(method : ProjectNativeInstanceMethod) : Bool
      parameters = method.parameters
      method.result_type.kind.reference? && parameters.size <= 1 &&
        parameters.all? { |parameter| !parameter.instance_variable && parameter.value_type.kind.int32? }
    end

    protected def self.reference_int32_signature?(method : ProjectNativeInstanceMethod) : Bool
      parameters = method.parameters
      method.name != "initialize" && method.result_type.kind.int32? && parameters.size == 2 &&
        parameters[0].value_type.kind.reference? && parameters[1].value_type.kind.int32? &&
        parameters.none?(&.instance_variable)
    end

    # An Int32 method with objects of its own can take references and Int32
    # values in any number and order. It only reads the references or links
    # its objects to them, so two of them can name the same object.
    protected def self.borrowing_signature?(method : ProjectNativeInstanceMethod) : Bool
      parameters = method.parameters
      method.name != "initialize" && method.result_type.kind.int32? &&
        parameters.any?(&.value_type.kind.reference?) && parameters.none?(&.instance_variable) &&
        parameters.all? { |parameter| parameter.value_type.kind.reference? || parameter.value_type.kind.int32? }
    end

    # A strong field takes only an object of its declared class.
    protected def self.object_fits?(object : ProjectNativeInstanceTypeKey, field : ProjectNativeInstanceField) : Bool
      field.value_type.same_type?(ProjectNativeInstanceValueType.reference(object))
    end

    # A setter in a method stores a private object. If the method returns an
    # Int32, the setter can also store the method's reference parameter: the
    # caller keeps that object alive for the whole call.
    protected def self.setter_argument(
      method : ProjectNativeInstanceMethod,
      name : String?,
      locals : Hash(String, Int32),
      owners : Hash(Int32, ProjectNativeInstanceTypeKey),
    ) : Tuple(Int32, ProjectNativeInstanceTypeKey)?
      return unless name
      if id = locals[name]?
        return {id, owners[id]}
      end
      index = method.parameters.index { |parameter| parameter.name == name }
      return unless index && (nominal = method.parameters[index].value_type.nominal_key)
      {index + 1, nominal}
    end

    # A method can call a factory on an object that it owns. The result is
    # always new, so the caller can treat it as an object of its own.
    protected def self.factory_target?(target : ProjectNativeInstanceMethodIR) : Bool
      target.method.allocated_reference_signature? && !target.allocation.nil?
    end

    # The factory can keep a reference argument in its result. Both that
    # object and the result live at least as long as the calling method.
    protected def self.factory_reference(
      method : ProjectNativeInstanceMethod,
      node : SyntaxNode,
      type : ProjectNativeInstanceValueType,
      locals : Hash(String, Int32),
      owners : Hash(Int32, ProjectNativeInstanceTypeKey),
    ) : Int32?
      return unless node.kind.var? && node.children.empty? && (object = setter_argument(method, node.name, locals, owners))
      object[0] if type.same_type?(ProjectNativeInstanceValueType.reference(object[1]))
    end

    # A decimal literal or an Int32 parameter of the calling method. A local
    # cannot reuse a parameter's name, so the name alone identifies it.
    protected def self.scalar_argument(node : SyntaxNode, formals : Array(ProjectNativeInstanceIRFormal)) : Int32 | ProjectNativeInstanceIRFormal | Nil
      return ProjectNativeInstanceReferenceTailSource.literal(node) unless node.kind.var? && node.children.empty?
      formals.find { |formal| formal.value_type.kind.int32? && formal.parameter.try(&.name) == node.name }
    end

    # Whether any argument uses an Int32 parameter of the calling method.
    protected def self.passes_parameter?(call : ProjectNativeInstanceIRCall?) : Bool
      return false unless call
      call.argument_count.times.any? { |index| reads_parameter?(call.argument_at(index)) }
    end

    # The receiver and the method of a call whose arguments are all Int32
    # values. A call with one argument or a reference setter has its own rules.
    protected def self.several_scalars_target(
      inventory : ProjectNativeInstanceInventory,
      tree : SyntaxTree,
      expression : SyntaxNode,
      locals : Hash(String, Int32),
      owners : Hash(Int32, ProjectNativeInstanceTypeKey),
    ) : Tuple(Int32, ProjectNativeInstanceMethod)?
      name = expression.name
      return unless name && receiver_call?(expression) && expression.children.size != 2
      receiver = tree.resolve(expression.children.first)
      return unless receiver.kind.var? && receiver.children.empty? && (id = receiver.name.try { |local| locals[local]? })
      target = inventory.resolve_method(owners[id], name, expression.children.size - 1)
      return unless target && target.result_type.kind.int32? && scalar_signature?(target)
      {id, target} if target.parameters.all?(&.value_type.kind.int32?)
    end

    # `a.total` and `a.total()` are the same call.
    protected def self.receiver_call?(node : SyntaxNode) : Bool
      form = node.call_form
      node.kind.call? && !form.nil? && (form.receiver_parenthesized? || (form.receiver? && node.children.size == 1))
    end

    protected def self.reads_parameter?(argument : ProjectNativeInstanceIRScalarArgument?) : Bool
      case argument
      in Int32, Nil                    then false
      in ProjectNativeInstanceIRFormal then true
      in ProjectNativeInstanceIRComputedArgument
        reads_parameter?(argument.left) || reads_parameter?(argument.right)
      end
    end

    # Whether a constructor takes an Int32 parameter of the calling method.
    protected def self.initializes_from_parameter?(operation : ProjectNativeInstanceIROperation, formals : Array(ProjectNativeInstanceIRFormal)) : Bool
      return false unless operation.kind.initialize_field?
      return true if reads_parameter?(operation.initializer_scalar)
      operation.left_id.try { |id| formals[id]? }.try(&.value_type.kind.int32?) == true
    end

    # The field that a setter writes has the type of its parameter, so this
    # check alone keeps an object of another class out of the field.
    protected def self.setter_accepts?(method : ProjectNativeInstanceMethod, argument : ProjectNativeInstanceTypeKey) : Bool
      method.parameters.first?.try(&.value_type.same_type?(ProjectNativeInstanceValueType.reference(argument))) == true
    end

    private def validate! : Nil
      @inventory.authenticate_type!(@method.owner)
      selected = @inventory.resolve_method(@method.owner, @method.name, @method.parameters.size)
      unless selected && selected.same?(@method)
        raise ArgumentError.new("instance IR method is not the exact inventory binding")
      end
      snapshot = @inventory.bridge.hir_snapshot
      unless @operations.all? { |op| op.kind.initialize_field? || op.initializer_scalar.nil? }
        raise ArgumentError.new("initializer value is only permitted on field initialization")
      end
      unless @operations.all? { |op| op.return_choice.nil? || (op.kind.return_value? && op.same?(@operations.last) && allocation && @method.allocated_reference_signature?) }
        raise ArgumentError.new("reference return choice is only permitted on an allocating method's terminal return")
      end
      unless @operations.all? { |op| op.factory_call.nil? != op.kind.call_factory? }
        raise ArgumentError.new("a factory call needs its own operation")
      end
      unless @operations.all? { |op| op.inner_call.nil? != op.kind.inner_call? }
        raise ArgumentError.new("a call of an Int32 method needs its own operation")
      end
      unless @operations.all? { |op| op.local_slot.nil? != (op.kind.local_read? || op.kind.local_write?) && op.literal.nil? != op.kind.constant_int32? }
        raise ArgumentError.new("a local or a literal needs its own operation")
      end
      unless @operations.all? { |op| op.label.nil? != (op.kind.condition_test? || op.kind.jump? || op.kind.jump_label?) && (!op.jump_if? || op.kind.field_if? || op.kind.loop_condition? || op.kind.condition_test?) }
        raise ArgumentError.new("a label or a jump needs its own operation")
      end
      reference_forwarding = self.class.reference_forwarding_signature?(@method)
      allocated_reference = @method.allocated_reference_signature?
      reference_field_result = self.class.reference_field_result_signature?(@method)
      reference_int32 = self.class.reference_int32_signature?(@method)
      unless reference_forwarding || allocated_reference || reference_field_result || reference_int32 ||
             self.class.scalar_signature?(@method) ||
             (!allocation.nil? && self.class.borrowing_signature?(@method))
        raise ArgumentError.new("instance IR requires a supported scalar, reference, or reference-tail signature")
      end
      parameters = @method.parameters
      # A reference and an Int32 can feed either a tail counter or a local constructor.
      valid_profile = @reference_tail ? reference_int32 : (!reference_int32 || !allocation.nil?)
      unless @formals.size == parameters.size + 1 && valid_profile
        raise ArgumentError.new("instance IR formals or operation profile differ from its method signature")
      end

      receiver = @formals[0]
      raise ArgumentError.new("receiver formal id must be zero") unless receiver.value_id == 0
      raise ArgumentError.new("receiver formal cannot bind a source parameter") unless receiver.parameter.nil?
      raise ArgumentError.new("receiver formal type differs from exact owner") unless receiver.value_type.same_type?(ProjectNativeInstanceValueType.reference(@method.owner))
      parameters.each_with_index do |expected, index|
        formal = @formals[index + 1]
        bound = formal.parameter || raise ArgumentError.new("parameter formal has no source binding")
        unless formal.value_id == index + 1 && bound.syntax.source_ref == expected.syntax.source_ref &&
               bound.name == expected.name && bound.instance_variable == expected.instance_variable &&
               bound.value_type.same_type?(expected.value_type) && formal.value_type.same_type?(expected.value_type)
          raise ArgumentError.new("parameter formal differs from exact source parameter")
        end
        snapshot.resolve(bound.syntax)
      end

      origin = @inventory.bridge.source_origins.origin_for(@method.body.source_ref.unit_key) ||
               raise ArgumentError.new("method body is outside the sealed source closure")
      body = snapshot.resolve(@method.body)
      unless body.kind.method_body? && body.children.size == 1
        raise ArgumentError.new("method body no longer has the exact supported shape")
      end
      expression = origin.tree.resolve(body.children.first)
      if expression.kind.expressions? && expression.children.size == 1
        expression = origin.tree.resolve(expression.children.first)
      end
      if tail = @reference_tail
        validate_reference_tail!(origin, expression, tail)
        return
      end
      if reference_forwarding && expression.kind.var?
        validate_reference_return!(origin, expression, parameters.first)
        return
      end
      if reference_field_result && (!allocated_reference || expression.kind.instance_variable?)
        validate_reference_field_return!(origin, expression)
        return
      end
      if allocated_reference || allocation
        validate_allocation!(origin, expression, allocated_reference)
        return
      end

      if ProjectNativeInt32BodySource.applies?(origin, @method, expression)
        ProjectNativeInt32BodyReplay.new(@inventory, @method, origin, @operations).validate!(expression)
        @int32_body = true
        return
      end
      parameter = parameters.first
      raise ArgumentError.new("a straight body without objects takes one parameter") unless parameters.size == 1
      if expression.kind.expressions?
        validate_field_sequence!(origin, expression, parameter)
        return
      end

      field_source, addition_source = source_operation_handles!(origin, expression, parameter)
      raise ArgumentError.new("instance IR requires exact field, addition, and return operations") unless @operations.size == 3
      field_read, addition, return_value = @operations
      field = validate_field_read!(field_read, field_source)

      addition_node = snapshot.resolve(addition.source)
      binding = addition.core_binding || raise ArgumentError.new("integer addition has no authenticated core binding")
      binding_valid = case binding.operation
                      when .int32_checked_add?
                        binding.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32CheckedAdd) &&
                          addition.kind.checked_add_int32? && addition_node.name == "+"
                      when .int32_wrapping_add?
                        binding.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32WrappingAdd) &&
                          addition.kind.wrapping_add_int32? && addition_node.name == "&+"
                      when .int32_wrapping_subtract?
                        binding.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32WrappingSubtract) &&
                          addition.kind.wrapping_subtract_int32? && addition_node.name == "&-"
                      else
                        false
                      end
      unless binding_valid && addition.result_id == 3 && addition.receiver_id.nil? &&
             addition.field.nil? && addition.initializer.nil? && addition.scalar_call.nil? && addition.left_id == 2 && addition.right_id == 1 &&
             addition_node.kind.call? && addition_node.call_form.try(&.operator?) == true && addition_node.children.size == 2 &&
             addition.source.source_ref == addition_source.source_ref
        raise ArgumentError.new("integer add operands, operation, or source do not match the exact authenticated binding")
      end

      return_node = snapshot.resolve(return_value.source)
      unless return_value.kind.return_value? && return_value.result_id.nil? && return_value.receiver_id.nil? &&
             return_value.left_id == 3 && return_value.right_id.nil? && return_value.field.nil? && return_value.core_binding.nil? && return_value.initializer.nil? &&
             return_value.scalar_call.nil? && return_node.kind.method_body? && return_value.source.source_ref == @method.body.source_ref
        raise ArgumentError.new("return is not the exact terminal method-body result")
      end

      values = Array(ProjectNativeInstanceValueType?).new(2, nil)
      values[0] = receiver.value_type
      values[1] = @formals[1].value_type
      install_result!(values, field_read.result_id, field.value_type)
      left = value_type!(values, addition.left_id)
      right = value_type!(values, addition.right_id)
      unless left.kind.int32? && right.kind.int32?
        raise ArgumentError.new("integer add operands must both be Int32")
      end
      install_result!(values, addition.result_id, ProjectNativeInstanceValueType.int32)
      returned = value_type!(values, return_value.left_id)
      raise ArgumentError.new("return type differs from method result") unless returned.same_type?(@method.result_type)
    end

    # Replay operands and SSA IDs against the source traversal independently
    # of lowering. Checked operations remain ordered within their own arm,
    # including operations whose value is discarded.
    private def validate_field_sequence!(origin : ProjectSourceOrigin, expression : SyntaxNode, parameter : ProjectNativeInstanceParameter) : Nil
      events = ProjectNativeFieldSequenceSource.events(origin, expression) || raise ArgumentError.new("invalid field sequence control flow")
      cursor = 0
      next_id = 2
      final_id : Int32? = nil
      events.each_with_index do |event, index|
        role, statement = event
        if role == :if
          left, delta = ProjectNativeFieldSequenceSource.condition(origin, statement, parameter) || raise ArgumentError.new("invalid field condition")
          left_id = 1
          if left.kind.instance_variable?
            name = left.name
            field = name && name.starts_with?('@') ? @inventory.resolve_field(@method.owner, name[1..]) : nil
            raise ArgumentError.new("invalid condition field") unless field && field.value_type.kind.int32?
            op = @operations[cursor]? || raise ArgumentError.new("missing condition field read")
            unless op.kind.field_read? && op.result_id == next_id && op.receiver_id == 0 &&
                   op.left_id.nil? && op.right_id.nil? && op.field.try(&.same?(field)) &&
                   op.core_binding.nil? && op.initializer.nil? && op.scalar_call.nil? && exact_source?(origin, op.source, left)
              raise ArgumentError.new("condition field read differs from source or SSA")
            end
            left_id = next_id
            next_id += 1
            cursor += 1
          end
          op = @operations[cursor]? || raise ArgumentError.new("missing field condition")
          unless op.kind.field_if? && op.result_id.nil? && op.receiver_id.nil? && op.left_id == left_id &&
                 op.right_id == (delta ? 1 : nil) && op.field.nil? &&
                 op.core_binding.try(&.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32GreaterThan)) &&
                 op.initializer.nil? && op.scalar_call.nil? && exact_source?(origin, op.source, statement)
            raise ArgumentError.new("field condition differs from source or SSA")
          end
          cursor += 1
          next
        elsif role == :else || role == :end
          op = @operations[cursor]? || raise ArgumentError.new("missing field control marker")
          kind = role == :else ? op.kind.field_else? : op.kind.field_end?
          unless kind && op.result_id.nil? && op.receiver_id.nil? && op.left_id.nil? && op.right_id.nil? &&
                 op.field.nil? && op.core_binding.nil? && op.initializer.nil? && op.scalar_call.nil? &&
                 exact_source?(origin, op.source, statement)
            raise ArgumentError.new("field control marker differs from source")
          end
          cursor += 1
          next
        end
        terminal = index == events.size - 1
        assignment = statement.kind.assign?
        raise ArgumentError.new("terminal field sequence statement cannot assign") if assignment && terminal
        rhs = statement
        target : SyntaxNode? = nil
        if assignment
          raise ArgumentError.new("invalid field assignment") unless statement.children.size == 2
          target = origin.tree.resolve(statement.children.first)
          rhs = origin.tree.resolve(statement.children.last)
        end
        binary = rhs.kind.call?
        read : SyntaxNode? = nil
        if binary
          unless {"+", "&+", "&-"}.includes?(rhs.name) && rhs.call_form.try(&.operator?) == true && rhs.children.size == 2
            raise ArgumentError.new("invalid field sequence operator")
          end
          read = origin.tree.resolve(rhs.children.first)
          delta = origin.tree.resolve(rhs.children.last)
          raise ArgumentError.new("invalid field sequence parameter") unless delta.kind.var? && delta.children.empty? && delta.name == parameter.name
        elsif rhs.kind.instance_variable?
          raise ArgumentError.new("bare field read must be terminal") unless terminal && !assignment
          read = rhs
        else
          raise ArgumentError.new("only assignment may store the parameter") unless assignment && rhs.kind.var? && rhs.children.empty? && rhs.name == parameter.name
        end
        target_field : ProjectNativeInstanceField? = nil
        read_field : ProjectNativeInstanceField? = nil
        nodes = [target, read].compact
        nodes.each do |node|
          name = node.name
          unless node.kind.instance_variable? && node.children.empty? && name && name.starts_with?('@')
            raise ArgumentError.new("invalid field sequence receiver")
          end
          selected = @inventory.resolve_field(@method.owner, name[1..])
          unless selected && selected.value_type.kind.int32?
            raise ArgumentError.new("field sequence requires an exact Int32 field")
          end
          target_field = selected if node.same?(target)
          read_field = selected if node.same?(read)
        end
        value_id = 1
        if read
          op = @operations[cursor]? || raise ArgumentError.new("missing field read")
          unless op.kind.field_read? && op.result_id == next_id && op.receiver_id == 0 &&
                 op.left_id.nil? && op.right_id.nil? && op.field.try(&.same?(read_field.not_nil!)) &&
                 op.core_binding.nil? && op.initializer.nil? && op.scalar_call.nil? &&
                 exact_source?(origin, op.source, read)
            raise ArgumentError.new("field sequence read differs from source or SSA")
          end
          value_id = next_id
          next_id += 1
          cursor += 1
        end
        if binary
          op = @operations[cursor]? || raise ArgumentError.new("missing field arithmetic")
          binding = op.core_binding || raise ArgumentError.new("missing field arithmetic binding")
          unless exact_arithmetic?(rhs.name, op.kind, binding) && op.result_id == next_id && op.receiver_id.nil? && op.left_id == value_id &&
                 op.right_id == 1 && op.field.nil? && op.initializer.nil? && op.scalar_call.nil? &&
                 exact_source?(origin, op.source, rhs)
            raise ArgumentError.new("field arithmetic differs from source or SSA")
          end
          value_id = next_id
          next_id += 1
          cursor += 1
        end
        if assignment
          op = @operations[cursor]? || raise ArgumentError.new("missing field write")
          unless op.kind.field_write? && op.result_id.nil? && op.receiver_id == 0 &&
                 op.left_id == value_id && op.right_id.nil? && op.field.try(&.same?(target_field.not_nil!)) &&
                 op.core_binding.nil? && op.initializer.nil? && op.scalar_call.nil? &&
                 exact_source?(origin, op.source, statement)
            raise ArgumentError.new("field write differs from source or SSA")
          end
          cursor += 1
        end
        final_id = value_id if terminal
      end
      returned = @operations[cursor]? || raise ArgumentError.new("missing field sequence return")
      unless @operations.size == cursor + 1 && returned.kind.return_value? && returned.left_id == final_id &&
             returned.result_id.nil? && returned.receiver_id.nil? && returned.right_id.nil? &&
             returned.field.nil? && returned.core_binding.nil? && returned.initializer.nil? && returned.scalar_call.nil? &&
             returned.source.source_ref == @method.body.source_ref
        raise ArgumentError.new("field sequence return differs from source or SSA")
      end
      @inventory.bridge.hir_snapshot.resolve(returned.source)
    end

    private def exact_arithmetic?(name : String?, kind : ProjectNativeInstanceIROperationKind, binding : ProjectNativeCoreBinding) : Bool
      case name
      when "+"
        kind.checked_add_int32? && binding.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32CheckedAdd)
      when "&+"
        kind.wrapping_add_int32? && binding.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32WrappingAdd)
      when "&-"
        kind.wrapping_subtract_int32? && binding.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32WrappingSubtract)
      else
        false
      end
    end

    private def exact_scalar_argument?(origin : ProjectSourceOrigin, node : SyntaxNode, argument : ProjectNativeInstanceIRScalarArgument?) : Bool
      return false if argument.nil?
      return self.class.scalar_argument(node, @formals) == argument unless argument.is_a?(ProjectNativeInstanceIRComputedArgument)
      return false unless node.kind.call? && node.call_form.try(&.operator?) == true && node.children.size == 2
      left, right = node.children.map { |ref| self.class.scalar_argument(origin.tree.resolve(ref), @formals) }
      left == argument.left && right == argument.right &&
        exact_arithmetic?(node.name, argument.kind, argument.core_binding) && exact_source?(origin, argument.source, node)
    end

    private def validate_reference_tail!(origin : ProjectSourceOrigin, expression : SyntaxNode, tail : ProjectNativeInstanceReferenceTail) : Nil
      expected = ProjectNativeInstanceReferenceTailSource.resolve(@inventory, @method, origin.tree, expression)
      unless expected && @operations.empty? && tail.base_value == expected.base_value && exact_source?(origin, tail.base_source, expected.base)
        raise ArgumentError.new("reference tail base differs from exact source body")
      end
      if store = tail.store
        unless (field = expected.field) && store.field.same?(field) && exact_source?(origin, store.source, expected.assignment.not_nil!)
          raise ArgumentError.new("reference tail store differs from exact source field or value")
        end
      elsif expected.field
        raise ArgumentError.new("reference tail omits its source field store")
      end
      if call = tail.call
        unless (target = expected.target) && call.target.same?(target) && exact_source?(origin, call.source, expected.call.not_nil!) &&
               call.comparison.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32GreaterThan) &&
               call.decrement.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32WrappingSubtract)
          raise ArgumentError.new("reference tail call differs from exact source target or pinned arithmetic")
        end
      elsif expected.target
        raise ArgumentError.new("reference tail omits its source call")
      end
    end

    private def exact_source?(origin : ProjectSourceOrigin, source : ProjectHirNodeHandle, node : SyntaxNode) : Bool
      @inventory.bridge.hir_snapshot.resolve(source)
      source.source_ref == @inventory.bridge.to_hir(origin.ref(node.ref)).source_ref
    end

    private def validate_field_read!(
      field_read : ProjectNativeInstanceIROperation,
      field_source : ProjectHirNodeHandle,
    ) : ProjectNativeInstanceField
      field_node = @inventory.bridge.hir_snapshot.resolve(field_read.source)
      field = field_read.field || raise ArgumentError.new("field read has no exact field owner")
      selected = @inventory.resolve_field(@method.owner, field.name)
      unless field.owner.same_type?(@method.owner) && selected && selected.same?(field)
        raise ArgumentError.new("field read does not use the exact inventory field binding")
      end
      unless field_read.kind.field_read? && field_read.result_id == @formals.size && field_read.receiver_id == 0 &&
             field_read.left_id.nil? && field_read.right_id.nil? && field_read.core_binding.nil? && field_read.initializer.nil? &&
             field_read.scalar_call.nil? && field_node.kind.instance_variable? &&
             field_node.name == "@#{field.name}" && field_read.source.source_ref == field_source.source_ref
        raise ArgumentError.new("field read is not the exact source read from the physical receiver")
      end
      field
    end

    private def validate_reference_field_return!(origin : ProjectSourceOrigin, expression : SyntaxNode) : Nil
      raise ArgumentError.new("reference field return requires one field read and one return") unless @operations.size == 2
      read, returned = @operations
      source = @inventory.bridge.to_hir(origin.ref(expression.ref))
      field = validate_field_read!(read, source)
      unless field.value_type.same_type?(@method.result_type) &&
             returned.kind.return_value? && returned.left_id == read.result_id &&
             returned.result_id.nil? && returned.receiver_id.nil? && returned.right_id.nil? &&
             returned.field.nil? && returned.core_binding.nil? && returned.initializer.nil? && returned.scalar_call.nil? &&
             returned.source.source_ref == source.source_ref
        raise ArgumentError.new("reference field return does not preserve the exact field value")
      end
      @inventory.bridge.hir_snapshot.resolve(returned.source)
    end

    private def validate_reference_return!(
      origin : ProjectSourceOrigin,
      expression : SyntaxNode,
      parameter : ProjectNativeInstanceParameter,
    ) : Nil
      operation = @operations.first?
      formal_name = case operation.try(&.left_id)
                    when 0 then "self"
                    when 1 then parameter.name
                    end
      expected_source = @inventory.bridge.to_hir(origin.ref(expression.ref))
      unless @operations.size == 1 && operation && operation.kind.return_value? &&
             formal_name && expression.kind.var? && expression.children.empty? && expression.name == formal_name &&
             operation.result_id.nil? && operation.receiver_id.nil? &&
             operation.right_id.nil? && operation.field.nil? && operation.core_binding.nil? && operation.initializer.nil? && operation.scalar_call.nil? &&
             operation.source.source_ref == expected_source.source_ref
        raise ArgumentError.new("reference return must preserve the exact source formal")
      end
      @inventory.bridge.hir_snapshot.resolve(operation.source)
    end

    private def validate_allocation!(
      origin : ProjectSourceOrigin,
      expression : SyntaxNode,
      returns_reference : Bool,
    ) : Nil
      unless expression.kind.expressions? && expression.children.size >= 2
        raise ArgumentError.new("method allocation requires a construction assignment and a terminal local expression")
      end
      locals = {} of String => Int32
      owners = {} of Int32 => ProjectNativeInstanceTypeKey
      constructed = Set(Int32).new
      reads_scalar = false
      if returns_reference && nested_factory_objects > MAX_NESTED_FACTORY_OBJECTS
        raise ArgumentError.new("the factories called from a factory create too many objects")
      end
      cursor = 0
      next_id = @formals.size
      terminal = origin.tree.resolve(expression.children.last)
      last_call : Int32? = nil
      expression.children.each do |ref|
        statement = origin.tree.resolve(ref)
        break if statement.same?(terminal) && returns_reference
        if statement.kind.assign?
          raise ArgumentError.new("invalid local allocation alias") if statement.same?(terminal) || statement.children.size != 2
          destination = origin.tree.resolve(statement.children.first)
          value = origin.tree.resolve(statement.children.last)
          unless destination.kind.var? && destination.children.empty? && (name = destination.name) &&
                 name != "_" && name != "self" && !@formals.any? { |formal| formal.parameter.try(&.name) == name } && !locals.has_key?(name)
            raise ArgumentError.new("invalid local allocation alias")
          end
          if value.kind.var? && value.children.empty? && (source_name = value.name) && locals.has_key?(source_name)
            locals[name] = locals[source_name]
          elsif !locals.empty? && value.kind.call? && value.name != "new"
            klass = validate_factory_call!(origin, value, locals, owners, cursor, next_id)
            reads_scalar ||= @operations[cursor].factory_call.not_nil!.any? { |argument| self.class.reads_parameter?(argument.scalar) }
            cursor += 1
            locals[name] = next_id
            owners[next_id] = klass
            next_id += 1
          else
            unless locals.empty? || (value.kind.call? && value.name == "new")
              raise ArgumentError.new("invalid local allocation alias")
            end
            klass = constructed_class!(origin, value)
            count = validate_constructor!(origin, value, klass, cursor, next_id, locals, owners)
            reads_scalar ||= @operations[cursor, count].any? { |op| self.class.initializes_from_parameter?(op, @formals) }
            cursor += count
            locals[name] = next_id
            owners[next_id] = klass
            constructed << next_id
            next_id += 1
          end
        else
          if ProjectNativeLocalChoiceSource.choice?(statement)
            validate_local_choice!(origin, statement, locals, owners, cursor, next_id)
            reads_scalar = true
          else
            validate_local_call!(origin, statement, locals, owners, cursor, next_id)
            reads_scalar ||= self.class.passes_parameter?(@operations[cursor].scalar_call)
          end
          cursor += 1
          last_call = next_id
          next_id += 1
        end
      end
      if !returns_reference && self.class.scalar_signature?(@method) && @method.parameters.size > 1 && !reads_scalar
        raise ArgumentError.new("multiple scalar formals require a local reference choice or a forwarded parameter")
      end
      returned = @operations[cursor]? || raise ArgumentError.new("missing allocation return")
      if returns_reference && ProjectNativeLocalChoiceSource.choice?(terminal)
        choice = returned.return_choice || raise ArgumentError.new("missing allocated return choice")
        validate_choice_arms!(origin, terminal, choice, returning: true) do |node, id|
          unless node.kind.var? && node.children.empty? && node.name.try { |name| locals[name]? } == id && owners[id].same_type?(@method.owner) && constructed.includes?(id)
            raise ArgumentError.new("return choice must use exact constructed local references")
          end
        end
        unless cursor + 1 == @operations.size && returned.kind.return_value? && returned.left_id.nil? &&
               returned.result_id.nil? && returned.receiver_id.nil? && returned.right_id.nil? &&
               returned.field.nil? && returned.core_binding.nil? && returned.initializer.nil? &&
               returned.scalar_call.nil? && @inventory.bridge.hir_snapshot.resolve(returned.source).same?(terminal)
          raise ArgumentError.new("allocated return choice must use the exact terminal source")
        end
        return
      end
      expected_return_id = if returns_reference
                             unless terminal.kind.var? && terminal.children.empty? && (returned_name = terminal.name) && (reference_id = locals[returned_name]?) &&
                                    owners[reference_id].same_type?(@method.owner) && constructed.includes?(reference_id)
                               raise ArgumentError.new("allocated return must use the exact constructed reference")
                             end
                             reference_id
                           else
                             unless terminal.kind.call? && last_call && @operations[cursor - 1].scalar_call.try(&.reference_id).nil?
                               raise ArgumentError.new("local allocation must return the exact scalar call result")
                             end
                             last_call
                           end
      unless cursor + 1 == @operations.size && returned.kind.return_value? && returned.left_id == expected_return_id &&
             returned.result_id.nil? && returned.receiver_id.nil? && returned.right_id.nil? &&
             returned.field.nil? && returned.core_binding.nil? && returned.initializer.nil? && returned.scalar_call.nil? && returned.return_choice.nil? &&
             @inventory.bridge.hir_snapshot.resolve(returned.source).same?(terminal)
        raise ArgumentError.new("allocated return must use the exact constructed reference") if returns_reference
        raise ArgumentError.new("local allocation must return the exact scalar call result")
      end
    end

    private def validate_factory_call!(
      origin : ProjectSourceOrigin,
      expression : SyntaxNode,
      locals : Hash(String, Int32),
      owners : Hash(Int32, ProjectNativeInstanceTypeKey),
      operation_index : Int32,
      result_id : Int32,
    ) : ProjectNativeInstanceTypeKey
      operation = @operations[operation_index]? || raise ArgumentError.new("missing factory call")
      call = operation.factory_call || raise ArgumentError.new("missing sealed factory call")
      name = expression.name
      unless name && expression.call_form.try(&.receiver_parenthesized?) == true && expression.children.size >= 2
        raise ArgumentError.new("a factory call requires a local receiver and arguments")
      end
      receiver = origin.tree.resolve(expression.children.first)
      receiver_id = receiver.name.try { |local| locals[local]? }
      raise ArgumentError.new("a factory call requires a local receiver and arguments") unless receiver.kind.var? && receiver.children.empty? && receiver_id
      owner = owners[receiver_id]
      target = @inventory.resolve_method(owner, name, expression.children.size - 1)
      unless target && !target.same?(@method) && call.target.class == ProjectNativeInstanceMethodIR &&
             call.target.inventory.same?(@inventory) && call.target.method.same?(target) &&
             self.class.factory_target?(call.target)
        raise ArgumentError.new("a factory call requires a method that returns a new object")
      end
      parameters = target.parameters
      unless call.size == parameters.size && parameters.each_with_index.all? { |parameter, index|
               node = origin.tree.resolve(expression.children[index + 1])
               argument = call[index]
               if parameter.value_type.kind.int32?
                 argument.reference_id.nil? && exact_scalar_argument?(origin, node, argument.scalar)
               else
                 reference_id = self.class.factory_reference(@method, node, parameter.value_type, locals, owners)
                 argument.scalar.nil? && !reference_id.nil? && reference_id == argument.reference_id
               end
             }
        raise ArgumentError.new("factory arguments must match the source and the parameter types")
      end
      unless operation.kind.call_factory? && operation.result_id == result_id && operation.receiver_id == receiver_id &&
             operation.left_id.nil? && operation.right_id.nil? && operation.field.nil? && operation.core_binding.nil? &&
             operation.initializer.nil? && operation.scalar_call.nil? &&
             @inventory.bridge.hir_snapshot.resolve(operation.source).same?(expression)
        raise ArgumentError.new("factory call must use its exact receiver, result and source")
      end
      owner
    end

    # Read the class from the source path. It can be any inventoried class,
    # since only the return requires the method's result type.
    private def constructed_class!(origin : ProjectSourceOrigin, call : SyntaxNode) : ProjectNativeInstanceTypeKey
      receiver = call.children.first?.try { |ref| origin.tree.resolve(ref) }
      raise ArgumentError.new("construction must select an exact class") unless receiver
      path = receiver.children.map { |ref| origin.tree.resolve(ref) }
      names = path.compact_map(&.name)
      klass = @inventory.class_for_path(names).try(&.type_key)
      unless receiver.kind.path? && receiver.path_is_absolute && path.all?(&.kind.path_segment?) &&
             names.size == path.size && klass
        raise ArgumentError.new("construction must select an exact class")
      end
      klass
    end

    private def validate_constructor!(
      origin : ProjectSourceOrigin,
      call : SyntaxNode,
      klass : ProjectNativeInstanceTypeKey,
      cursor : Int32,
      result_id : Int32,
      objects : Hash(String, Int32),
      owners : Hash(Int32, ProjectNativeInstanceTypeKey),
    ) : Int32
      unless ProjectNativeInstanceConstructInstruction.constructor_call?(call)
        raise ArgumentError.new("method allocation does not match its source binding and constructor")
      end
      arguments = call.children.skip(1).map { |ref| origin.tree.resolve(ref) }
      allocation = @operations[cursor]? || raise ArgumentError.new("missing allocation")
      snapshot = @inventory.bridge.hir_snapshot
      unless allocation.kind.allocate? && allocation.result_id == result_id &&
             allocation.receiver_id.nil? && allocation.left_id.nil? && allocation.right_id.nil? &&
             allocation.field.nil? && allocation.core_binding.nil? && allocation.initializer.nil? &&
             allocation.scalar_call.nil? && snapshot.resolve(allocation.source).same?(call)
        raise ArgumentError.new("allocation must use its exact source constructor call")
      end
      initialization = @operations[cursor + 1]? || raise ArgumentError.new("missing field initialization")
      initializer = initialization.initializer
      invalid_write = "field initialization must write the exact sealed initializer field to the allocated receiver using the source argument"
      unless initializer && initializer.class == ProjectNativeInstanceInitializerIR && initializer.inventory.same?(@inventory) &&
             initializer.klass.type_key.same_type?(klass)
        raise ArgumentError.new(invalid_write)
      end
      writes = initializer.field_writes
      initializer_formals = initializer.formals
      unless !writes.empty? && arguments.size == initializer_formals.size - 1
        raise ArgumentError.new("constructor arguments and initialization count differ")
      end
      writes.each_with_index do |write, index|
        op = @operations[cursor + index + 1]? || raise ArgumentError.new("missing field initialization")
        selected = @inventory.resolve_field(klass, write.field.name)
        value_id : Int32? = nil
        scalar : Int32 | ProjectNativeInstanceIRComputedArgument | Nil = nil
        if write.zero_fill?
          raise ArgumentError.new(invalid_write) unless write.field.value_type.kind.int32_array?
        elsif write.value_id == 0
          # A sealed initializer self-write refers to the newly allocated object.
          value_id = result_id
          unless index == writes.size - 1 && write.field.value_type.same_type?(ProjectNativeInstanceValueType.reference(klass))
            raise ArgumentError.new("invalid initializer self write")
          end
        else
          unless write.value_id > 0 && write.value_id <= arguments.size
            raise ArgumentError.new("missing constructor argument")
          end
          argument = arguments[write.value_id - 1]
          # Validate the operand against the source independently of lowering's name lookup.
          operand = op.left_id
          if argument.kind.var? && argument.children.empty? && operand && operand > 0 &&
             (formal = @formals[operand]?) && formal.parameter.try(&.name) == argument.name &&
             formal.value_type.same_type?(write.field.value_type)
            value_id = operand
          elsif argument.kind.var? && argument.children.empty? && operand &&
                argument.name.try { |name| objects[name]? } == operand &&
                self.class.object_fits?(owners[operand], write.field)
            value_id = operand
          elsif write.field.value_type.kind.int32? && argument.kind.number_literal? &&
                (payload = argument.integer_literal) && (payload.kind.decimal? || payload.kind.decimal_int32?)
            scalar = payload.int32_value || raise ArgumentError.new("constructor literal must fit Int32")
          elsif write.field.value_type.kind.bool? && (literal = ProjectNativeInt32BodySource.bool_literal(argument))
            scalar = literal
          elsif write.field.value_type.kind.int32? &&
                (computed = op.initializer_scalar).is_a?(ProjectNativeInstanceIRComputedArgument) &&
                exact_scalar_argument?(origin, argument, computed)
            scalar = computed
          else
            raise ArgumentError.new(invalid_write)
          end
          unless initializer_formals[write.value_id]?.try(&.value_type.same_type?(write.field.value_type))
            raise ArgumentError.new("constructor argument differs from initializer formal type")
          end
        end
        unless op.kind.initialize_field? && op.result_id.nil? && op.receiver_id == result_id &&
               op.left_id == value_id && op.initializer_scalar == scalar && op.right_id.nil? &&
               op.core_binding.nil? && op.scalar_call.nil? && op.initializer.try(&.same?(initializer)) &&
               write.receiver_id == 0 && write.field.owner.same_type?(klass) &&
               selected.try(&.same?(write.field)) && op.field.try(&.same?(write.field)) &&
               snapshot.resolve(op.source).same?(snapshot.resolve(write.source))
          raise ArgumentError.new(invalid_write)
        end
      end
      1 + writes.size
    end

    # Check the sealed tree against the original syntax independently of lowering.
    # Each stack entry carries the source arm and the reference selected when
    # all nested conditions take their first arm.
    private def validate_local_choice!(
      origin : ProjectSourceOrigin,
      statement : SyntaxNode,
      locals : Hash(String, Int32),
      owners : Hash(Int32, ProjectNativeInstanceTypeKey),
      operation_index : Int32,
      result_id : Int32,
    ) : Nil
      operation = @operations[operation_index]? || raise ArgumentError.new("missing local choice")
      call = operation.scalar_call || raise ArgumentError.new("missing local choice call")
      root = call.choice || raise ArgumentError.new("missing sealed local choice")
      receiver_id = operation.receiver_id
      target = call.target.method
      store = call.target.local_reference_setter
      owner = receiver_id.try { |id| owners[id]? }
      unless operation.kind.call_int32? && operation.result_id == result_id && receiver_id && owner &&
             operation.left_id.nil? && operation.right_id.nil? && operation.field.nil? &&
             operation.core_binding.nil? && operation.initializer.nil? && call.projection.nil? &&
             @inventory.bridge.hir_snapshot.resolve(operation.source).same?(statement) &&
             call.target.class == ProjectNativeInstanceMethodIR && call.target.inventory.same?(@inventory) &&
             store && !target.same?(@method) && call.reference_id == root.then_id
        raise ArgumentError.new("local choice requires one exact reference setter")
      end
      validate_choice_arms!(origin, statement, root, returning: false) do |node, reference_id|
        unless node.kind.call? && node.call_form.try(&.receiver_parenthesized?) == true && node.children.size == 3 &&
               node.name.try { |name| @inventory.resolve_method(owner, name, 2).try(&.same?(target)) }
          raise ArgumentError.new("local choice arms must call the same setter")
        end
        receiver, argument, literal = node.children.map { |ref| origin.tree.resolve(ref) }
        actual_receiver = receiver.name.try { |name| locals[name]? }
        actual_reference, reference_class = self.class.setter_argument(@method, argument.name, locals, owners) || {nil, nil}
        value = ProjectNativeInstanceReferenceTailSource.literal(literal)
        unless receiver.kind.var? && receiver.children.empty? && argument.kind.var? && argument.children.empty? &&
               actual_receiver == receiver_id && actual_reference && actual_reference == reference_id &&
               reference_class && self.class.setter_accepts?(target, reference_class) &&
               !value.nil? && value == call.argument && call.several.nil?
          raise ArgumentError.new("local choice must preserve exact operands and literal")
        end
      end
    end

    # Replay the complete source tree independently of lowering. The caller
    # checks each leaf against the local names in scope at this operation.
    private def validate_choice_arms!(
      origin : ProjectSourceOrigin,
      statement : SyntaxNode,
      root : ProjectNativeInstanceIRReferenceChoice,
      *,
      returning : Bool,
      & : SyntaxNode, Int32 ->
    ) : Nil
      pending = [{statement, root.as(ProjectNativeInstanceIRReferenceChoice?), root.then_id}]
      until pending.empty?
        node, choice, reference_id = pending.pop
        if choice
          condition, yes, no = ProjectNativeLocalChoiceSource.parts(origin, node, returning: returning) ||
                               raise ArgumentError.new("local choice requires two explicit arms")
          yes, no = no, yes if node.kind.unless?
          guard = ProjectNativeLocalChoiceSource.guard(condition, origin, @formals) ||
                  raise ArgumentError.new("local choice requires an Int32 formal compared with a decimal Int32")
          unless choice.class == ProjectNativeInstanceIRReferenceChoice &&
                 guard == {choice.parameter_id, choice.threshold} &&
                 reference_id == choice.then_id &&
                 choice.comparison.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32GreaterThan) &&
                 @inventory.bridge.hir_snapshot.resolve(choice.condition).same?(condition) &&
                 @inventory.bridge.hir_snapshot.resolve(choice.then_call).same?(yes) &&
                 @inventory.bridge.hir_snapshot.resolve(choice.else_call).same?(no)
            raise ArgumentError.new("local choice guard or arms differ from source")
          end
          pending << {no, choice.else_choice, choice.else_id}
          pending << {yes, choice.then_choice, choice.then_id}
        else
          yield node, reference_id
        end
      end
    end

    private def validate_local_call!(
      origin : ProjectSourceOrigin,
      expression : SyntaxNode,
      locals : Hash(String, Int32),
      owners : Hash(Int32, ProjectNativeInstanceTypeKey),
      operation_index : Int32,
      result_id : Int32,
    ) : Nil
      name = expression.name
      if several = self.class.several_scalars_target(@inventory, origin.tree, expression, locals, owners)
        return validate_several_scalars!(origin, expression, several, operation_index, result_id)
      end
      if expression.kind.call? && name && expression.call_form.try(&.receiver_parenthesized?) == true && expression.children.size == 3
        receiver, argument, literal = expression.children.map { |ref| origin.tree.resolve(ref) }
        store_receiver_id = receiver.name.try { |n| locals[n]? }
        reference_id, reference_class = self.class.setter_argument(@method, argument.name, locals, owners) || {nil, nil}
        value = ProjectNativeInstanceReferenceTailSource.literal(literal)
        operation = @operations[operation_index]? || raise ArgumentError.new("missing local reference store call")
        call = operation.scalar_call
        owner = store_receiver_id.try { |id| owners[id]? }
        target = owner.try { |key| @inventory.resolve_method(key, name, 2) }
        store = call.try(&.target.local_reference_setter)
        unless receiver.kind.var? && receiver.children.empty? && argument.kind.var? && argument.children.empty? &&
               store_receiver_id && reference_id && reference_class && owner && !value.nil? && target && store && call &&
               self.class.setter_accepts?(target, reference_class) &&
               call.target.class == ProjectNativeInstanceMethodIR && call.target.inventory.same?(@inventory) &&
               call.target.method.same?(target) && !target.same?(@method) && call.projection.nil? &&
               call.reference_id == reference_id && call.argument == value && call.several.nil? && call.choice.nil? &&
               operation.kind.call_int32? && operation.result_id == result_id && operation.receiver_id == store_receiver_id &&
               operation.left_id.nil? && operation.right_id.nil? && operation.field.nil? && operation.core_binding.nil? &&
               operation.initializer.nil? && @inventory.bridge.hir_snapshot.resolve(operation.source).same?(expression)
          raise ArgumentError.new("local reference store must use its exact operands and source setter")
        end
        return
      end
      unless name && self.class.receiver_call?(expression) && expression.children.size <= 2
        raise ArgumentError.new("local allocation requires exact receiver calls")
      end
      arity = expression.children.size - 1
      receiver = origin.tree.resolve(expression.children.first)
      operation = @operations[operation_index]? || raise ArgumentError.new("missing local allocation call")
      call = operation.scalar_call
      base = receiver
      while base.kind.call? && !base.children.empty?
        base = origin.tree.resolve(base.children.first)
      end
      owner = base.name.try { |n| locals[n]? }.try { |id| owners[id]? } ||
              raise ArgumentError.new("local call must start at a constructed local")
      receiver_id : Int32? = nil
      if receiver.kind.call?
        path = call.try(&.projection) || raise ArgumentError.new("missing projection path")
        nodes = [] of SyntaxNode
        base = receiver
        while base.kind.call?
          unless ProjectNativeInstanceMethodIR.receiver_call?(base) && base.children.size <= 2 && base.name
            raise ArgumentError.new("projection must use exact receiver getter calls")
          end
          nodes << base
          base = origin.tree.resolve(base.children.first)
        end
        receiver_id = base.name.try { |n| locals[n]? }
        unless base.kind.var? && base.children.empty? && receiver_id && nodes.size == path.size
          raise ArgumentError.new("projection must start at a fresh local and match the source path")
        end
        path.each_with_index do |projection, index|
          node = nodes[nodes.size - 1 - index]
          getter = node.name.try { |n| @inventory.resolve_method(owner, n, node.children.size - 1) }
          step_argument = projection.argument
          argument_matches = if node.children.size == 1
                               step_argument.nil?
                             else
                               step_literal = origin.tree.resolve(node.children.last)
                               step_payload = step_literal.integer_literal
                               step_literal.kind.number_literal? && step_payload && (step_payload.kind.decimal? || step_payload.kind.decimal_int32?) &&
                                 !step_argument.nil? && step_argument == step_payload.int32_value
                             end
          unless argument_matches && getter && ProjectNativeInstanceMethodIR.reference_field_result_signature?(getter) &&
                 projection.target.class == ProjectNativeInstanceMethodIR &&
                 projection.target.inventory.same?(@inventory) && projection.target.method.same?(getter) &&
                 @inventory.bridge.hir_snapshot.resolve(projection.source).same?(node)
            raise ArgumentError.new("projection must match the exact nominal getter and source literal")
          end
          field = projection.target.reference_getter_read.try(&.field)
          unless field && @inventory.resolve_field(owner, field.name).try(&.same?(field)) &&
                 field.value_type.same_type?(getter.result_type) && (nominal = field.value_type.nominal_key)
            raise ArgumentError.new("projection getter must directly read the exact reference field")
          end
          owner = nominal
        end
        unless call && call.target.projected_scalar_read
          raise ArgumentError.new("projection requires a method that computes with one field read")
        end
      else
        raise ArgumentError.new("direct local call cannot contain a projection") if arity == 0 || call.try(&.projection)
        receiver_id = receiver.name.try { |n| locals[n]? }
        raise ArgumentError.new("direct local receiver must be a variable") unless receiver.kind.var? && receiver.children.empty?
      end
      target = @inventory.resolve_method(owner, name, arity)
      unless receiver_id && operation.kind.call_int32? && operation.result_id == result_id && operation.receiver_id == receiver_id &&
             operation.left_id.nil? && operation.right_id.nil? && operation.field.nil? &&
             operation.core_binding.nil? && operation.initializer.nil? && call && call.reference_id.nil? && call.choice.nil? &&
             (arity == 0 ? call.argument.nil? && call.several.try(&.empty?) : call.several.nil? && exact_scalar_argument?(origin, origin.tree.resolve(expression.children.last), call.argument)) &&
             target && !target.same?(@method) && call.target.class == ProjectNativeInstanceMethodIR && call.target.inventory.same?(@inventory) &&
             call.target.method.same?(target) && target.result_type.kind.int32? && target.parameters.all?(&.value_type.kind.int32?) &&
             call.target.reference_tail.nil? && @inventory.bridge.hir_snapshot.resolve(operation.source).same?(expression)
        raise ArgumentError.new("local allocation call must use the exact constructed receiver, scalar target, and source argument")
      end
      unless call.target.allocation.nil? || call.projection.nil?
        raise ArgumentError.new("a projected read cannot call an allocating method")
      end
    end

    private def validate_several_scalars!(
      origin : ProjectSourceOrigin,
      expression : SyntaxNode,
      expected : Tuple(Int32, ProjectNativeInstanceMethod),
      operation_index : Int32,
      result_id : Int32,
    ) : Nil
      receiver_id, target = expected
      operation = @operations[operation_index]? || raise ArgumentError.new("missing call without arguments or with several")
      call = operation.scalar_call
      unless operation.kind.call_int32? && operation.result_id == result_id && operation.receiver_id == receiver_id &&
             operation.left_id.nil? && operation.right_id.nil? && operation.field.nil? &&
             operation.core_binding.nil? && operation.initializer.nil? && call &&
             call.reference_id.nil? && call.choice.nil? && call.projection.nil? &&
             call.argument_count == target.parameters.size && call.argument == call.several.try(&.first?) &&
             target.parameters.size.times.all? { |index| exact_scalar_argument?(origin, origin.tree.resolve(expression.children[index + 1]), call.argument_at(index)) } &&
             !target.same?(@method) && call.target.class == ProjectNativeInstanceMethodIR && call.target.inventory.same?(@inventory) &&
             call.target.method.same?(target) && (call.target.allocation || call.target.int32_body?) &&
             @inventory.bridge.hir_snapshot.resolve(operation.source).same?(expression)
        raise ArgumentError.new("a call without arguments or with several must use its exact receiver, method and source arguments")
      end
    end

    private def source_operation_handles!(
      origin : ProjectSourceOrigin,
      expression : SyntaxNode,
      parameter : ProjectNativeInstanceParameter,
    ) : Tuple(ProjectHirNodeHandle, ProjectHirNodeHandle)
      unless expression.kind.call? && {"+", "&+", "&-"}.includes?(expression.name) &&
             expression.call_form.try(&.operator?) == true && expression.children.size == 2
        raise ArgumentError.new("method body is not one exact supported binary Int32 operator")
      end
      left = origin.tree.resolve(expression.children.first)
      right = origin.tree.resolve(expression.children.last)
      field_name = left.name || raise ArgumentError.new("method field source has no name")
      unless left.kind.instance_variable? && left.children.empty? && field_name.starts_with?('@') &&
             right.kind.var? && right.name == parameter.name
        raise ArgumentError.new("method operands do not bind one field and the exact source parameter")
      end
      field = @inventory.resolve_field(@method.owner, field_name[1..]) ||
              raise ArgumentError.new("method field read does not resolve on exact owner")
      unless field.value_type.kind.int32?
        raise ArgumentError.new("method field is outside the Int32 instance profile")
      end
      {
        @inventory.bridge.to_hir(origin.ref(left.ref)),
        @inventory.bridge.to_hir(origin.ref(expression.ref)),
      }
    end

    private def install_result!(
      values : Array(ProjectNativeInstanceValueType?),
      result_id : Int32?,
      type : ProjectNativeInstanceValueType,
    ) : Nil
      id = result_id || raise ArgumentError.new("value operation has no result id")
      raise ArgumentError.new("instance IR value ids must be nonnegative and in SSA order") unless id >= 0 && id == values.size
      values << type
    end

    private def value_type!(values : Array(ProjectNativeInstanceValueType?), id : Int32?) : ProjectNativeInstanceValueType
      index = id || raise ArgumentError.new("instance IR operand is missing")
      raise ArgumentError.new("instance IR operand id cannot be negative") if index < 0
      values[index]? || raise ArgumentError.new("instance IR operand is not defined before use")
    end
  end

  abstract class ProjectNativeInstanceIRBuildResult
  end

  class ProjectNativeInstanceIRBuilt < ProjectNativeInstanceIRBuildResult
    getter ir : ProjectNativeInstanceMethodIR

    def initialize(@ir : ProjectNativeInstanceMethodIR)
    end
  end

  class ProjectNativeInstanceIRRejected < ProjectNativeInstanceIRBuildResult
    getter code : String
    getter message : String
    getter source : ProjectHirNodeHandle?

    getter call_path : Array(ProjectNativeInstanceMethod)

    def initialize(@code : String, @message : String, @source : ProjectHirNodeHandle? = nil,
                   @call_path = [] of ProjectNativeInstanceMethod)
    end
  end

  private class ProjectNativeInstanceIRRefusal < Exception
    getter code : String
    getter source : ProjectHirNodeHandle?

    getter call_path : Array(ProjectNativeInstanceMethod)

    def initialize(@code : String, message : String, @source : ProjectHirNodeHandle? = nil,
                   @call_path = [] of ProjectNativeInstanceMethod)
      super(message)
    end
  end

  private record ProjectNativeInstanceReferenceTailShape,
    base_value : Int32,
    base : SyntaxNode,
    field : ProjectNativeInstanceField? = nil,
    assignment : SyntaxNode? = nil,
    target : ProjectNativeInstanceMethod? = nil,
    call : SyntaxNode? = nil,
    comparison : SyntaxNode? = nil,
    decrement : SyntaxNode? = nil

  private module ProjectNativeInstanceReferenceTailSource
    def self.resolve(
      inventory : ProjectNativeInstanceInventory,
      method : ProjectNativeInstanceMethod,
      tree : SyntaxTree,
      expression : SyntaxNode,
    ) : ProjectNativeInstanceReferenceTailShape?
      reference, counter = method.parameters
      assignment = nil
      field = nil
      if expression.kind.expressions?
        return nil unless expression.children.size == 2
        assignment = tree.resolve(expression.children.first)
        return nil unless assignment.kind.assign? && assignment.children.size == 2
        lhs = tree.resolve(assignment.children.first)
        rhs = tree.resolve(assignment.children.last)
        name = lhs.name
        return nil unless lhs.kind.instance_variable? && lhs.children.empty? && name && name.starts_with?('@') &&
                          named_local?(rhs, reference.name)
        field = inventory.resolve_field(method.owner, name[1..])
        return nil unless field && field.value_type.same_type?(reference.value_type)
        expression = tree.resolve(expression.children.last)
      end
      if base_value = literal(expression)
        return ProjectNativeInstanceReferenceTailShape.new(base_value, expression, field, assignment)
      end

      return nil unless expression.kind.if? && expression.end_span && expression.children.size == 3
      condition, call, base = expression.children.map { |child| tree.resolve(child) }
      return nil unless counter_operator?(tree, condition, counter.name, ">", 0)
      base_value = literal(base)
      name = call.name
      return nil unless base_value && call.kind.call? && name && call.call_form.try(&.receiver_parenthesized?) && call.children.size == 3
      receiver, argument, decrement = call.children.map { |child| tree.resolve(child) }
      return nil unless named_local?(receiver, "self") && named_local?(argument, reference.name) &&
                        counter_operator?(tree, decrement, counter.name, "&-", 1)
      target = inventory.resolve_method(method.owner, name, 2)
      return nil unless target && ProjectNativeInstanceMethodIR.reference_int32_signature?(target) &&
                        target.parameters.first.value_type.same_type?(reference.value_type)
      ProjectNativeInstanceReferenceTailShape.new(base_value, base, field, assignment, target, call, condition, decrement)
    end

    private def self.counter_operator?(tree : SyntaxTree, node : SyntaxNode, counter : String, operator : String, rhs : Int32) : Bool
      node.kind.call? && node.name == operator && node.call_form.try(&.operator?) == true &&
        node.children.size == 2 && named_local?(tree.resolve(node.children.first), counter) &&
        literal(tree.resolve(node.children.last)) == rhs
    end

    private def self.named_local?(node : SyntaxNode, name : String) : Bool
      node.kind.var? && node.name == name && node.children.empty?
    end

    def self.literal(node : SyntaxNode) : Int32?
      return nil unless node.kind.number_literal?
      payload = node.integer_literal
      payload.int32_value if payload && (payload.kind.decimal? || payload.kind.decimal_int32?)
    end
  end

  # Recognize an explicit block with one statement in each arm. An arm may
  # itself be an explicit block; elsif shares its parent's end and is rejected.
  private module ProjectNativeLocalChoiceSource
    def self.choice?(node : SyntaxNode) : Bool
      node.kind.if? || node.kind.unless?
    end

    def self.parts(origin : ProjectSourceOrigin, node : SyntaxNode, *, returning : Bool = false) : Tuple(SyntaxNode, SyntaxNode, SyntaxNode)?
      ending = node.end_span
      return nil unless choice?(node) && ending && node.children.size == 3
      condition, yes, no = node.children.map { |ref| origin.tree.resolve(ref) }
      return nil unless no.span.end_byte <= ending.start_byte
      yes = origin.tree.resolve(yes.children.first) if yes.kind.expressions? && yes.children.size == 1
      no = origin.tree.resolve(no.children.first) if no.kind.expressions? && no.children.size == 1
      return nil unless {yes, no}.all? { |arm| choice?(arm) || (returning ? arm.kind.var? : arm.kind.call?) }
      {condition, yes, no}
    end

    def self.guard(condition : SyntaxNode, origin : ProjectSourceOrigin, formals : Array(ProjectNativeInstanceIRFormal)) : Tuple(Int32, Int32)?
      return nil unless condition.kind.call? && condition.name == ">" && condition.call_form.try(&.operator?) == true && condition.children.size == 2
      left, right = condition.children.map { |ref| origin.tree.resolve(ref) }
      threshold = ProjectNativeInstanceReferenceTailSource.literal(right)
      return nil unless left.kind.var? && left.children.empty? && !threshold.nil?
      formal = formals.find { |f| f.value_type.kind.int32? && f.parameter.try(&.name) == left.name }
      {formal.value_id, threshold} if formal
    end
  end

  # Flatten only explicit block conditionals. The event sources remain the
  # original syntax nodes, including the exact else body and owning if.
  private module ProjectNativeFieldSequenceSource
    def self.events(origin : ProjectSourceOrigin, expression : SyntaxNode) : Array(Tuple(Symbol, SyntaxNode))?
      events = [] of Tuple(Symbol, SyntaxNode)
      return nil unless expression.kind.expressions? && expression.children.size >= 2
      return nil unless append_body(origin, expression, events)
      return nil unless events.last.first == :statement
      events
    end

    private def self.append_body(origin : ProjectSourceOrigin, body : SyntaxNode, events : Array(Tuple(Symbol, SyntaxNode))) : Bool
      return false if body.kind.nop?
      statements = body.kind.expressions? ? body.children.map { |ref| origin.tree.resolve(ref) } : [body]
      return false if statements.empty?
      statements.each do |statement|
        if statement.kind.if?
          return false unless append_if(origin, statement, events)
        else
          events << {:statement, statement}
        end
      end
      true
    end

    private def self.append_if(origin : ProjectSourceOrigin, node : SyntaxNode, events : Array(Tuple(Symbol, SyntaxNode))) : Bool
      ending = node.end_span
      return false unless ending && node.children.size == 3
      condition, yes, no = node.children.map { |ref| origin.tree.resolve(ref) }
      # The syntax tree already owns the keywords. An elsif shares the
      # outer end, whereas a nested if ends inside the owning arm.
      return false unless no.span.end_byte <= ending.start_byte
      events << {:if, condition}
      return false unless append_body(origin, yes, events)
      events << {:else, no}
      return false unless append_body(origin, no, events)
      events << {:end, node}
      true
    end

    # Return the exact left operand and whether the right operand is delta.
    def self.condition(origin : ProjectSourceOrigin, node : SyntaxNode, parameter : ProjectNativeInstanceParameter) : Tuple(SyntaxNode, Bool)?
      return nil unless node.kind.call? && node.name == ">" && node.call_form.try(&.operator?) == true && node.children.size == 2
      left, right = node.children.map { |ref| origin.tree.resolve(ref) }
      return nil unless parameter?(left, parameter) || field?(left)
      literal = right.integer_literal
      zero = right.kind.number_literal? && literal && (literal.kind.decimal? || literal.kind.decimal_int32?) && literal.int32_value == 0
      return nil unless zero || parameter?(right, parameter)
      {left, !zero}
    end

    # Whether every value of the body is a field, the parameter, or one
    # operation on a field and the parameter. The fields of such a body can
    # leave memory.
    def self.covers?(origin : ProjectSourceOrigin, expression : SyntaxNode, parameter : ProjectNativeInstanceParameter) : Bool
      return binary?(origin, expression, parameter) unless expression.kind.expressions?
      return false unless list = events(origin, expression)
      list.each_with_index.all? do |event, index|
        role, node = event
        terminal = index == list.size - 1
        case role
        when :if
          !condition(origin, node, parameter).nil?
        when :statement
          if node.kind.assign? && node.children.size == 2
            target, value = node.children.map { |ref| origin.tree.resolve(ref) }
            !terminal && field?(target) && (parameter?(value, parameter) || binary?(origin, value, parameter))
          else
            binary?(origin, node, parameter) || (terminal && field?(node))
          end
        else
          true
        end
      end
    end

    private def self.binary?(origin : ProjectSourceOrigin, node : SyntaxNode, parameter : ProjectNativeInstanceParameter) : Bool
      return false unless node.kind.call? && {"+", "&+", "&-"}.includes?(node.name) && node.call_form.try(&.operator?) == true && node.children.size == 2
      field?(origin.tree.resolve(node.children.first)) && parameter?(origin.tree.resolve(node.children.last), parameter)
    end

    private def self.field?(node : SyntaxNode) : Bool
      node.kind.instance_variable? && node.children.empty?
    end

    private def self.parameter?(node : SyntaxNode, parameter : ProjectNativeInstanceParameter) : Bool
      node.kind.var? && node.children.empty? && node.name == parameter.name
    end
  end

  # Lower a scalar expression, a reference return, a sealed allocation, or
  # a bounded reference tail. The physical receiver is SSA formal zero.
  class ProjectNativeInstanceMethodLowerer
    def self.lower(
      inventory : ProjectNativeInstanceInventory,
      method : ProjectNativeInstanceMethod,
      core_bindings : ProjectNativeCoreBindingSet? = nil,
      macro_call_admission : ProjectNativeMacroCallAdmission? = nil,
    ) : ProjectNativeInstanceIRBuildResult
      begin
        inventory.authenticate_type!(method.owner)
      rescue ArgumentError
        return ProjectNativeInstanceIRRejected.new("ForeignMethod", "instance method owner belongs to another inventory")
      end
      selected = inventory.resolve_method(method.owner, method.name, method.parameters.size)
      unless selected && selected.not_nil!.declaration.source_ref == method.declaration.source_ref
        return ProjectNativeInstanceIRRejected.new("ForeignMethod", "instance method is not from this exact inventory")
      end
      builder = ProjectNativeInstanceMethodLowering.new(inventory, selected.not_nil!, core_bindings, macro_call_admission)
      ProjectNativeInstanceIRBuilt.new(builder.build)
    rescue ex : ProjectNativeInstanceIRRefusal
      ProjectNativeInstanceIRRejected.new(ex.code, ex.message.not_nil!, ex.source, ex.call_path)
    rescue ex : ArgumentError | IndexError | OverflowError
      ProjectNativeInstanceIRRejected.new("InvalidInstanceMethod", "instance method IR failed source or type validation")
    end
  end

  private class ProjectNativeInstanceMethodLowering
    # Source controls this depth, and lowering recurses once per level.
    MAX_CALL_DEPTH = 64

    # One lowering per declaration, even if several callers reach it. The
    # active methods are those whose bodies still wait for a nested target.
    def initialize(
      @inventory : ProjectNativeInstanceInventory,
      @method : ProjectNativeInstanceMethod,
      @core_bindings : ProjectNativeCoreBindingSet?,
      @macro_call_admission : ProjectNativeMacroCallAdmission?,
      @targets = {} of ProjectNativeInstanceMethod => ProjectNativeInstanceMethodIR,
      @active = Set(ProjectNativeInstanceMethod).new,
      @incomplete = {} of ProjectNativeInstanceMethod => ProjectNativeInstanceIRCallee,
    )
    end

    private def lower_target(method : ProjectNativeInstanceMethod, allow_allocation : Bool = false) : ProjectNativeInstanceMethodIR
      @targets[method] ||= self.class.new(@inventory, method, @core_bindings, @macro_call_admission, @targets, @active, @incomplete).build(allow_allocation)
    end

    private def too_deep(source : ProjectHirNodeHandle) : ProjectNativeInstanceIRRefusal
      refusal("UnsupportedLocalAllocationCall", "allocating methods nest more than #{MAX_CALL_DEPTH} calls deep", source)
    end

    # An Int32 method calls another one, or itself, on its own receiver or on
    # the object in a field.
    private def lower_inner_call_target(target : ProjectNativeInstanceMethod, source : ProjectHirNodeHandle) : ProjectNativeInstanceIRCallee
      if callee = @incomplete[target]?
        return callee
      end
      allocating = refusal("AllocatingMethodCall", "an Int32 method without objects cannot call one that creates objects", source)
      raise allocating if @active.includes?(target)
      deep = refusal("UnsupportedMethodCall", "Int32 methods nest more than #{MAX_CALL_DEPTH} calls deep", source)
      raise deep if @active.size > MAX_CALL_DEPTH
      begin
        body = lower_target(target, allow_allocation: true)
      rescue error : ProjectNativeInstanceIRRefusal
        raise ProjectNativeInstanceIRRefusal.new(error.code, error.message.not_nil!, error.source || source, [target] + error.call_path)
      end
      raise allocating unless body.allocation_count == 0
      # A target lowered earlier on a shorter path brings its own depth.
      raise deep if @active.size + body.call_depth > MAX_CALL_DEPTH
      ProjectNativeInstanceIRCallee.new(body)
    end

    def build(allow_allocation : Bool = true) : ProjectNativeInstanceMethodIR
      reference_forwarding = ProjectNativeInstanceMethodIR.reference_forwarding_signature?(@method)
      allocated_reference = @method.allocated_reference_signature?
      reference_field_result = ProjectNativeInstanceMethodIR.reference_field_result_signature?(@method)
      reference_int32 = ProjectNativeInstanceMethodIR.reference_int32_signature?(@method)
      scalar = ProjectNativeInstanceMethodIR.scalar_signature?(@method)
      borrowing = ProjectNativeInstanceMethodIR.borrowing_signature?(@method)
      unless @method.name != "initialize" && (reference_forwarding || allocated_reference || reference_field_result || scalar || borrowing)
        raise refusal("UnsupportedInstanceMethodSignature", "instance methods require a supported scalar, reference, or reference-tail signature", @method.declaration)
      end
      snapshot = @inventory.bridge.hir_snapshot
      origin = @inventory.bridge.source_origins.origin_for(@method.body.source_ref.unit_key) ||
               raise refusal("MissingMethodOrigin", "method body source unit is outside the sealed closure")
      body = snapshot.resolve(@method.body)
      unless body.kind.method_body? && body.children.size == 1
        message = allocated_reference ? "allocated return requires a construction assignment followed by its local" : "method body must contain one direct expression"
        raise refusal("UnsupportedInstanceMethodBody", message, @method.body)
      end
      expression = snapshot.resolve(@inventory.bridge.to_hir(origin.ref(body.children.first)))
      if expression.kind.expressions? && expression.children.size == 1
        expression = snapshot.resolve(@inventory.bridge.to_hir(origin.ref(expression.children.first)))
      end
      formals = [ProjectNativeInstanceIRFormal.issue(0, ProjectNativeInstanceValueType.reference(@method.owner), nil)]
      @method.parameters.each_with_index do |formal, index|
        formals << ProjectNativeInstanceIRFormal.issue(index + 1, formal.value_type, formal)
      end
      expression_handle = @inventory.bridge.to_hir(origin.ref(expression.ref))
      local_allocation = expression.kind.expressions? && expression.children.size >= 2 &&
                         local_assignment?(origin, origin.tree.resolve(expression.children.first))
      if reference_int32 && !(allow_allocation && local_allocation)
        tail = lower_reference_tail!(origin, expression, expression_handle)
        return ProjectNativeInstanceMethodIR.issue(@inventory, @method, formals, [] of ProjectNativeInstanceIROperation, tail)
      end
      if borrowing && !(allow_allocation && local_allocation)
        raise refusal("UnsupportedInstanceMethodSignature", "an Int32 method with these parameters must start with an object of its own", @method.declaration)
      end
      if reference_field_result && (!allocated_reference || expression.kind.instance_variable?)
        field_name = expression.name
        unless expression.kind.instance_variable? && expression.children.empty? && field_name && field_name.starts_with?('@')
          raise refusal("UnsupportedReferenceFieldReturn", "reference field result requires a direct read of the exact instance field", expression_handle)
        end
        field = @inventory.resolve_field(@method.owner, field_name[1..])
        unless field && field.value_type.same_type?(@method.result_type)
          raise refusal("InvalidReferenceFieldResult", "returned field type differs from the nominal result annotation", expression_handle)
        end
        operations = [
          ProjectNativeInstanceIROperation.field_read(formals.size, field, expression_handle),
          ProjectNativeInstanceIROperation.return_value(formals.size, expression_handle),
        ]
        return ProjectNativeInstanceMethodIR.issue(@inventory, @method, formals, operations)
      end
      if scalar && ProjectNativeInt32BodySource.applies?(origin, @method, expression)
        @active << @method
        recursive = @incomplete[@method] = ProjectNativeInstanceIRCallee.new(@method)
        inner_call_target = ->lower_inner_call_target(ProjectNativeInstanceMethod, ProjectHirNodeHandle)
        operations = ProjectNativeInt32BodyLowering.new(@inventory, @method, origin, @core_bindings, @macro_call_admission, inner_call_target).lower(expression)
        @active.delete(@method)
        @incomplete.delete(@method)
        ir = ProjectNativeInstanceMethodIR.issue(@inventory, @method, formals, operations)
        recursive.complete(ir)
        return ir
      end
      parameter = @method.parameters.first
      if allow_allocation && ((allocated_reference && (!reference_forwarding || expression.kind.expressions?)) ||
         ((scalar || borrowing) && local_allocation))
        if @active.size >= MAX_CALL_DEPTH
          raise too_deep(expression_handle)
        end
        @active << @method
        operations = lower_allocation(origin, expression, formals, allocated_reference)
        @active.delete(@method)
        return ProjectNativeInstanceMethodIR.issue(@inventory, @method, formals, operations)
      end
      if scalar && @method.parameters.size == 1 && expression.kind.expressions?
        operations = lower_field_sequence(origin, expression, parameter)
        return ProjectNativeInstanceMethodIR.issue(@inventory, @method, formals, operations)
      end
      if reference_forwarding
        unless expression.kind.var? && expression.children.empty? && {"self", parameter.name}.includes?(expression.name)
          raise refusal("UnsupportedReferenceReturn", "reference-forwarding methods must return self or the exact reference parameter", expression_handle)
        end
        returned_id = expression.name == "self" ? 0 : 1
        operations = [ProjectNativeInstanceIROperation.return_value(returned_id, expression_handle)]
        return ProjectNativeInstanceMethodIR.issue(@inventory, @method, formals, operations)
      end
      unless scalar && @method.parameters.size == 1 && expression.kind.call? && {"+", "&+", "&-"}.includes?(expression.name) && expression.call_form.try(&.operator?) == true && expression.children.size == 2
        raise refusal("UnsupportedInstanceMethodExpression", "method expression must be an exact supported binary Int32 operator", expression_handle)
      end
      left = origin.tree.resolve(expression.children.first)
      right = origin.tree.resolve(expression.children.last)
      field_name = left.name
      unless left.kind.instance_variable? && left.children.empty? && field_name && field_name.starts_with?('@')
        raise refusal("UnsupportedInstanceFieldRead", "operator left operand must be one direct instance-field read", @inventory.bridge.to_hir(origin.ref(left.ref)))
      end
      field = @inventory.resolve_field(@method.owner, field_name.not_nil![1..]) ||
              raise refusal("UnknownInstanceField", "instance field read does not resolve on the exact receiver type", @inventory.bridge.to_hir(origin.ref(left.ref)))
      unless field.value_type.kind.int32?
        raise refusal("InvalidInstanceFieldReadType", "first arithmetic profile requires an Int32 field", @inventory.bridge.to_hir(origin.ref(left.ref)))
      end
      unless right.kind.var? && right.name == parameter.name
        raise refusal("UnresolvedInstanceMethodParameter", "operator right operand must name the sole explicit parameter", @inventory.bridge.to_hir(origin.ref(right.ref)))
      end

      core_binding = scalar_binding!(origin, expression, expression_handle)
      left_handle = @inventory.bridge.to_hir(origin.ref(left.ref))
      body_handle = @method.body
      operations = [
        ProjectNativeInstanceIROperation.field_read(2, field, left_handle),
        ProjectNativeInstanceIROperation.binary_int32(3, 2, 1, core_binding, expression_handle),
        ProjectNativeInstanceIROperation.return_value(3, body_handle),
      ]
      ProjectNativeInstanceMethodIR.issue(@inventory, @method, formals, operations)
    end

    private def scalar_binding!(origin : ProjectSourceOrigin, expression : SyntaxNode, source : ProjectHirNodeHandle) : ProjectNativeCoreBinding
      if message = @macro_call_admission.try(&.refusal_for_revision_call(origin.revision, origin.tree, expression))
        raise refusal("MacroAdmissionRefused", message, source)
      end
      binding = case expression.name
                when "+"  then @core_bindings.try(&.checked_int32_add_for(@inventory))
                when "&+" then @core_bindings.try(&.wrapping_int32_add_for(@inventory))
                when "&-" then @core_bindings.try(&.wrapping_int32_subtract_for(@inventory))
                end
      binding || raise refusal("UnresolvedOperatorBinding", "operator spelling and scalar annotations do not prove the selected pinned Int32 operation", source)
    end

    private def local_assignment?(origin : ProjectSourceOrigin, node : SyntaxNode) : Bool
      node.kind.assign? && node.children.size == 2 && origin.tree.resolve(node.children.first).kind.var?
    end

    private def lower_field_sequence(
      origin : ProjectSourceOrigin,
      expression : SyntaxNode,
      parameter : ProjectNativeInstanceParameter,
    ) : Array(ProjectNativeInstanceIROperation)
      bridge = @inventory.bridge
      operations = [] of ProjectNativeInstanceIROperation
      next_id = 2
      events = ProjectNativeFieldSequenceSource.events(origin, expression) ||
               raise refusal("UnsupportedInstanceMethodBody", "field sequence requires explicit structured branches and a terminal result", @method.body)
      events.each_with_index do |event, index|
        role, statement = event
        source = bridge.to_hir(origin.ref(statement.ref))
        if role == :if
          left, delta = ProjectNativeFieldSequenceSource.condition(origin, statement, parameter) ||
                        raise refusal("UnsupportedFieldCondition", "compare an Int32 field or parameter with '>' against zero or the parameter", source)
          if message = @macro_call_admission.try(&.refusal_for_revision_call(origin.revision, origin.tree, statement))
            raise refusal("MacroAdmissionRefused", message, source)
          end
          binding = @core_bindings.try(&.int32_greater_than_for(@inventory)) ||
                    raise refusal("UnresolvedOperatorBinding", "field condition requires authenticated signed Int32 comparison", source)
          left_id = 1
          if left.kind.instance_variable?
            name = left.name
            field = name && name.starts_with?('@') ? @inventory.resolve_field(@method.owner, name[1..]) : nil
            unless field && field.value_type.kind.int32?
              raise refusal("InvalidFieldCondition", "field condition requires an exact Int32 field", source)
            end
            operations << ProjectNativeInstanceIROperation.field_read(next_id, field, bridge.to_hir(origin.ref(left.ref)))
            left_id = next_id
            next_id += 1
          end
          operations << ProjectNativeInstanceIROperation.field_if(left_id, delta ? 1 : nil, binding, source)
          next
        elsif role == :else || role == :end
          kind = role == :else ? ProjectNativeInstanceIROperationKind::FieldElse : ProjectNativeInstanceIROperationKind::FieldEnd
          operations << ProjectNativeInstanceIROperation.field_marker(kind, source)
          next
        end
        assignment = statement.kind.assign?
        terminal = index == events.size - 1
        target : SyntaxNode? = nil
        rhs = statement
        if assignment
          unless !terminal && statement.children.size == 2
            raise refusal("UnsupportedInstanceMethodExpression", "field assignment must precede the result", source)
          end
          target = origin.tree.resolve(statement.children.first)
          rhs = origin.tree.resolve(statement.children.last)
        end
        read : SyntaxNode? = nil
        binary = rhs.kind.call?
        if binary
          unless {"+", "&+", "&-"}.includes?(rhs.name) && rhs.call_form.try(&.operator?) == true && rhs.children.size == 2
            raise refusal("UnsupportedInstanceMethodExpression", "unsupported field sequence operator", source)
          end
          read = origin.tree.resolve(rhs.children.first)
          delta = origin.tree.resolve(rhs.children.last)
          unless delta.kind.var? && delta.children.empty? && delta.name == parameter.name
            raise refusal("UnresolvedInstanceMethodParameter", "field arithmetic requires the exact parameter", source)
          end
        elsif rhs.kind.instance_variable? && terminal
          read = rhs
        elsif !(assignment && rhs.kind.var? && rhs.children.empty? && rhs.name == parameter.name)
          raise refusal("UnsupportedInstanceMethodExpression", "unsupported field sequence value", source)
        end
        target_field : ProjectNativeInstanceField? = nil
        read_field : ProjectNativeInstanceField? = nil
        [target, read].compact.each do |node|
          name = node.name
          unless node.kind.instance_variable? && node.children.empty? && name && name.starts_with?('@')
            raise refusal("UnsupportedInstanceFieldRead", "field sequence requires a direct receiver field", source)
          end
          selected = @inventory.resolve_field(@method.owner, name[1..])
          unless selected && selected.value_type.kind.int32?
            raise refusal("InvalidInstanceFieldReadType", "field sequence requires an exact Int32 field", source)
          end
          target_field = selected if node.same?(target)
          read_field = selected if node.same?(read)
        end
        value_id = 1
        if read
          operations << ProjectNativeInstanceIROperation.field_read(next_id, read_field.not_nil!, bridge.to_hir(origin.ref(read.ref)))
          value_id = next_id
          next_id += 1
        end
        if binary
          binary_source = bridge.to_hir(origin.ref(rhs.ref))
          binding = scalar_binding!(origin, rhs, binary_source)
          operations << ProjectNativeInstanceIROperation.binary_int32(next_id, value_id, 1, binding, binary_source)
          value_id = next_id
          next_id += 1
        end
        if assignment
          operations << ProjectNativeInstanceIROperation.field_write(value_id, target_field.not_nil!, source)
        end
        operations << ProjectNativeInstanceIROperation.return_value(value_id, @method.body) if terminal
      end
      operations
    end

    private def lower_reference_tail!(origin : ProjectSourceOrigin, expression : SyntaxNode, source : ProjectHirNodeHandle) : ProjectNativeInstanceReferenceTail
      shape = ProjectNativeInstanceReferenceTailSource.resolve(@inventory, @method, origin.tree, expression) ||
              raise refusal("UnsupportedReferenceTail", "reference-tail body requires an optional exact field store and a literal or guarded same-receiver tail call", source)
      bridge = @inventory.bridge
      store = if field = shape.field
                ProjectNativeInstanceReferenceStore.new(field, bridge.to_hir(origin.ref(shape.assignment.not_nil!.ref)))
              end
      call = if target = shape.target
               call_node = shape.call.not_nil!
               call_handle = bridge.to_hir(origin.ref(call_node.ref))
               if admission = @macro_call_admission
                 {call_node, shape.comparison.not_nil!, shape.decrement.not_nil!}.each do |node|
                   if message = admission.refusal_for_revision_call(origin.revision, origin.tree, node)
                     raise refusal("MacroAdmissionRefused", message, bridge.to_hir(origin.ref(node.ref)))
                   end
                 end
               end
               comparison = @core_bindings.try(&.int32_greater_than_for(@inventory))
               decrement = @core_bindings.try(&.wrapping_int32_subtract_for(@inventory))
               unless comparison && decrement
                 raise refusal("UnresolvedOperatorBinding", "reference tail requires authenticated signed Int32 comparison and wrapping subtraction", call_handle)
               end
               ProjectNativeInstanceReferenceTailCall.new(target, call_handle, comparison, decrement)
             end
      ProjectNativeInstanceReferenceTail.new(shape.base_value, bridge.to_hir(origin.ref(shape.base.ref)), store, call)
    end

    private def lower_allocation(
      origin : ProjectSourceOrigin,
      expression : SyntaxNode,
      formals : Array(ProjectNativeInstanceIRFormal),
      returns_reference : Bool,
    ) : Array(ProjectNativeInstanceIROperation)
      unless expression.kind.expressions? && expression.children.size >= 2
        raise refusal("UnsupportedInstanceMethodBody", "allocated return requires a construction assignment followed by its local", @method.body)
      end
      first = origin.tree.resolve(expression.children.first)
      unless first.kind.assign? && first.children.size == 2
        raise refusal("UnsupportedMethodConstruction", "bind the constructed object to a fresh local", @inventory.bridge.to_hir(origin.ref(first.ref)))
      end
      operations = [] of ProjectNativeInstanceIROperation
      locals = {} of String => Int32
      owners = {} of Int32 => ProjectNativeInstanceTypeKey
      constructed = Set(Int32).new
      nested_objects = 0
      reads_scalar = false
      parameters = {} of String => ProjectNativeInstanceIRFormal
      formals.each do |formal|
        next unless parameter = formal.parameter
        parameters[parameter.name] = formal
      end
      next_id = formals.size
      result = origin.tree.resolve(expression.children.last)
      result_handle = @inventory.bridge.to_hir(origin.ref(result.ref))
      last_call : Int32? = nil
      expression.children.each do |ref|
        statement = origin.tree.resolve(ref)
        source = @inventory.bridge.to_hir(origin.ref(statement.ref))
        break if returns_reference && statement.same?(result)
        if statement.kind.assign?
          if statement.same?(result)
            raise refusal("UnsupportedLocalAllocationCall", "end the local allocation method with a scalar call", source)
          end
          if statement.children.size != 2
            raise refusal("UnsupportedLocalAllocationAlias", "bind a fresh local to an already constructed local or alias", source)
          end
          destination = origin.tree.resolve(statement.children.first)
          value = origin.tree.resolve(statement.children.last)
          unless destination.kind.var? && destination.children.empty? && (name = destination.name) &&
                 name != "_" && name != "self" && !parameters.has_key?(name) && !locals.has_key?(name)
            if locals.empty?
              raise refusal("UnsupportedMethodConstruction", "bind the constructed object to a fresh local", @inventory.bridge.to_hir(origin.ref(destination.ref)))
            end
            raise refusal("UnsupportedLocalAllocationAlias", "bind a fresh local to an already constructed local or alias", source)
          end
          if value.kind.var? && value.children.empty? && (source_name = value.name) && locals.has_key?(source_name)
            locals[name] = locals[source_name]
          elsif value.kind.call? && value.name != "new" && local_receiver?(origin, value, locals)
            operation = lower_factory_call(origin, value, formals, locals, owners, next_id)
            factory = operation.factory_call.not_nil!
            nested_objects += factory.target.shared_root_offset
            if returns_reference && nested_objects > ProjectNativeInstanceMethodIR::MAX_NESTED_FACTORY_OBJECTS
              raise refusal("UnsupportedLocalAllocationCall", "the factories called from a factory create more than #{ProjectNativeInstanceMethodIR::MAX_NESTED_FACTORY_OBJECTS} objects", source)
            end
            reads_scalar ||= factory.any? { |argument| ProjectNativeInstanceMethodIR.reads_parameter?(argument.scalar) }
            operations << operation
            locals[name] = next_id
            owners[next_id] = factory.target.method.owner
            next_id += 1
          else
            unless locals.empty? || (value.kind.call? && value.name == "new")
              raise refusal("UnsupportedLocalAllocationAlias", "bind a fresh local to an already constructed local or alias", source)
            end
            construction = lower_constructor(origin, value, parameters, next_id, returns_reference, locals, owners)
            reads_scalar ||= construction.any? { |operation| ProjectNativeInstanceMethodIR.initializes_from_parameter?(operation, formals) }
            operations.concat(construction)
            locals[name] = next_id
            owners[next_id] = construction[1].initializer.not_nil!.klass.type_key
            constructed << next_id
            next_id += 1
          end
        else
          if ProjectNativeLocalChoiceSource.choice?(statement)
            operation = lower_local_choice(origin, statement, source, formals, locals, owners, next_id)
            reads_scalar = true
            operations << operation
          else
            operations << lower_local_call(origin, statement, source, formals, locals, owners, next_id)
            reads_scalar ||= ProjectNativeInstanceMethodIR.passes_parameter?(operations.last.scalar_call)
          end
          last_call = next_id
          next_id += 1
        end
      end
      if !returns_reference && ProjectNativeInstanceMethodIR.scalar_signature?(@method) && @method.parameters.size > 1 && !reads_scalar
        raise refusal("UnsupportedInstanceMethodSignature", "multiple scalar formals require a local reference choice or a forwarded parameter", @method.declaration)
      end
      if returns_reference && ProjectNativeLocalChoiceSource.choice?(result)
        choice = lower_return_choice(origin, result, formals, locals, owners, constructed)
        operations << ProjectNativeInstanceIROperation.return_choice(choice, result_handle)
        return operations
      end
      returned_id = if returns_reference
                      unless result.kind.var? && result.children.empty? && (returned_name = result.name) && (reference_id = locals[returned_name]?)
                        raise refusal("UnsupportedReferenceReturn", "return the local bound by the construction assignment", result_handle)
                      end
                      require_result!(reference_id, owners, constructed, result_handle)
                      reference_id
                    else
                      unless result.kind.call? && last_call && operations.last.scalar_call.try(&.reference_id).nil?
                        raise refusal("UnsupportedLocalAllocationCall", "end the local allocation method with a scalar call", result_handle)
                      end
                      last_call
                    end
      operations << ProjectNativeInstanceIROperation.return_value(returned_id, result_handle)
      operations
    end

    private def local_receiver?(origin : ProjectSourceOrigin, call : SyntaxNode, locals : Hash(String, Int32)) : Bool
      return false unless call.call_form.try(&.receiver_parenthesized?) == true && call.children.size >= 2
      receiver = origin.tree.resolve(call.children.first)
      receiver.kind.var? && receiver.children.empty? && receiver.name.try { |name| locals.has_key?(name) } == true
    end

    private def lower_factory_call(
      origin : ProjectSourceOrigin,
      call : SyntaxNode,
      formals : Array(ProjectNativeInstanceIRFormal),
      locals : Hash(String, Int32),
      owners : Hash(Int32, ProjectNativeInstanceTypeKey),
      result_id : Int32,
    ) : ProjectNativeInstanceIROperation
      call_handle = @inventory.bridge.to_hir(origin.ref(call.ref))
      receiver_id = locals[origin.tree.resolve(call.children.first).name.not_nil!]
      target = @inventory.resolve_method(owners[receiver_id], call.name.not_nil!, call.children.size - 1)
      unless target && target.allocated_reference_signature?
        raise refusal("UnsupportedLocalAllocationCall", "a local can hold the result of a method that returns a new object of its own class", call_handle)
      end
      if message = @macro_call_admission.try(&.refusal_for_revision_call(origin.revision, origin.tree, call))
        raise refusal("MacroAdmissionRefused", message, call_handle)
      end
      arguments = target.parameters.map_with_index do |parameter, index|
        node = origin.tree.resolve(call.children[index + 1])
        if parameter.value_type.kind.int32?
          scalar = lower_scalar_argument(origin, node, formals)
        else
          reference_id = ProjectNativeInstanceMethodIR.factory_reference(@method, node, parameter.value_type, locals, owners)
        end
        if scalar.nil? && reference_id.nil?
          raise refusal("UnsupportedLocalAllocationCall", "a factory argument requires a decimal Int32 literal, an Int32 parameter, one +, &+ or &- of them, or an object of the parameter's class",
            @inventory.bridge.to_hir(origin.ref(node.ref)))
        end
        ProjectNativeInstanceIRFactoryArgument.new(reference_id, scalar)
      end
      leaf = lower_allocating_target(target, call_handle)
      unless ProjectNativeInstanceMethodIR.factory_target?(leaf)
        raise refusal("UnsupportedLocalAllocationCall", "a local can hold the result of a method that returns a new object of its own class", call_handle)
      end
      ProjectNativeInstanceIROperation.call_factory(result_id, receiver_id, ProjectNativeInstanceIRFactoryCall.new(leaf, arguments), call_handle)
    end

    private def lower_scalar_argument(
      origin : ProjectSourceOrigin,
      node : SyntaxNode,
      formals : Array(ProjectNativeInstanceIRFormal),
    ) : ProjectNativeInstanceIRScalarArgument?
      return ProjectNativeInstanceMethodIR.scalar_argument(node, formals) unless node.kind.call?
      return unless node.call_form.try(&.operator?) == true && node.children.size == 2 && {"+", "&+", "&-"}.includes?(node.name)
      left, right = node.children.map { |ref| ProjectNativeInstanceMethodIR.scalar_argument(origin.tree.resolve(ref), formals) }
      return if left.nil? || right.nil?
      source = @inventory.bridge.to_hir(origin.ref(node.ref))
      ProjectNativeInstanceIRComputedArgument.new(left, right, scalar_binding!(origin, node, source), source)
    end

    private def lower_allocating_target(target : ProjectNativeInstanceMethod, source : ProjectHirNodeHandle, allow_allocation : Bool = true) : ProjectNativeInstanceMethodIR
      if @active.includes?(target)
        raise refusal("UnsupportedLocalAllocationCall", "a method-local allocation cannot reenter its allocating method", source)
      end
      begin
        leaf = lower_target(target, allow_allocation: allow_allocation)
      rescue error : ProjectNativeInstanceIRRefusal
        raise ProjectNativeInstanceIRRefusal.new("UnsupportedLocalAllocationCall", "unsupported local receiver method: #{error.message}", error.source || source, [target] + error.call_path)
      end
      # A target lowered earlier on a shorter path brings its own depth.
      raise too_deep(source) if @active.size + leaf.call_depth > MAX_CALL_DEPTH
      leaf
    end

    private def lower_return_choice(
      origin : ProjectSourceOrigin,
      root : SyntaxNode,
      formals : Array(ProjectNativeInstanceIRFormal),
      locals : Hash(String, Int32),
      owners : Hash(Int32, ProjectNativeInstanceTypeKey),
      constructed : Set(Int32),
    ) : ProjectNativeInstanceIRReferenceChoice
      pending = [{root, false}]
      results = [] of Tuple(Int32, ProjectNativeInstanceIRReferenceChoice?)
      bridge = @inventory.bridge
      until pending.empty?
        node, expanded = pending.pop
        handle = bridge.to_hir(origin.ref(node.ref))
        if ProjectNativeLocalChoiceSource.choice?(node)
          condition, yes, no = ProjectNativeLocalChoiceSource.parts(origin, node, returning: true) ||
                               raise refusal("UnsupportedReferenceReturn", "return choice requires two explicit local reference arms", handle)
          yes, no = no, yes if node.kind.unless?
          unless expanded
            pending << {node, true}
            pending << {no, false}
            pending << {yes, false}
            next
          end
          guard = ProjectNativeLocalChoiceSource.guard(condition, origin, formals) ||
                  raise refusal("UnsupportedReferenceReturn", "return choice requires an Int32 formal compared with a decimal Int32", handle)
          formal, threshold = guard
          condition_handle = bridge.to_hir(origin.ref(condition.ref))
          if message = @macro_call_admission.try(&.refusal_for_revision_call(origin.revision, origin.tree, condition))
            raise refusal("MacroAdmissionRefused", message, condition_handle)
          end
          comparison = @core_bindings.try(&.int32_greater_than_for(@inventory)) ||
                       raise refusal("UnresolvedOperatorBinding", "return choice requires authenticated signed Int32 comparison", condition_handle)
          else_id, else_choice = results.pop
          then_id, then_choice = results.pop
          choice = ProjectNativeInstanceIRReferenceChoice.new(formal, else_id, comparison, condition_handle,
            bridge.to_hir(origin.ref(yes.ref)), bridge.to_hir(origin.ref(no.ref)), threshold, then_id, then_choice, else_choice)
          results << {then_id, choice}
        else
          reference_id = node.name.try { |name| locals[name]? }
          unless node.kind.var? && node.children.empty? && reference_id
            raise refusal("UnsupportedReferenceReturn", "return choice must use an exact constructed local reference", handle)
          end
          require_result!(reference_id, owners, constructed, handle)
          results << {reference_id, nil}
        end
      end
      results.first.last.not_nil!
    end

    # A body can create objects of any class, but returns only one of its own
    # class that it constructs itself.
    private def require_result!(id : Int32, owners : Hash(Int32, ProjectNativeInstanceTypeKey), constructed : Set(Int32), handle : ProjectHirNodeHandle) : Nil
      unless owners[id].same_type?(@method.owner)
        raise refusal("UnsupportedReferenceReturn", "return an object of ::#{@method.owner.qualified_name}, the method's result class", handle)
      end
      unless constructed.includes?(id)
        raise refusal("UnsupportedReferenceReturn", "return an object that the method constructs itself, not the result of another method", handle)
      end
    end

    private def lower_constructor(
      origin : ProjectSourceOrigin,
      call : SyntaxNode,
      parameters : Hash(String, ProjectNativeInstanceIRFormal),
      result_id : Int32,
      returns_reference : Bool,
      locals : Hash(String, Int32),
      owners : Hash(Int32, ProjectNativeInstanceTypeKey),
    ) : Array(ProjectNativeInstanceIROperation)
      call_handle = @inventory.bridge.to_hir(origin.ref(call.ref))
      klass = @inventory.class_for_path(@method.owner.qualified_path) ||
              raise refusal("UnknownConstructorOwner", "constructor does not resolve on the exact inventory owner", call_handle)
      selected = nil
      if ProjectNativeInstanceConstructInstruction.constructor_call?(call)
        receiver = origin.tree.resolve(call.children.first)
        path = receiver.children.map { |ref| origin.tree.resolve(ref) }
        if receiver.kind.path? && receiver.path_is_absolute && path.all? { |node| node.kind.path_segment? && node.name }
          selected = @inventory.class_for_path(path.compact_map(&.name))
        end
      end
      klass = selected || klass
      constructor_message = if klass.fields.size == 1 && parameters.size == 1 &&
                               parameters.first_value.value_type.same_type?(klass.fields.first.value_type)
                              "method allocation requires ::#{klass.type_key.qualified_name}.new(#{parameters.first_key})"
                            else
                              "method allocation requires an exact constructor of a known class"
                            end
      raise refusal("UnsupportedMethodConstruction", constructor_message, call_handle) unless selected
      if message = @macro_call_admission.try(&.refusal_for_revision_call(origin.revision, origin.tree, call))
        raise refusal("MacroAdmissionRefused", message, call_handle)
      end

      initializer = ProjectNativeInstanceInitializerLowerer.lower(@inventory, klass)
      case initializer
      when ProjectNativeInstanceInitializerBuilt
        writes = initializer.ir.field_writes
        arguments = call.children.skip(1).map { |ref| origin.tree.resolve(ref) }
        initializer_formals = initializer.ir.formals
        unless !writes.empty? && initializer_formals.size == arguments.size + 1
          message = if writes.size == 1
                      constructor_message
                    elsif returns_reference || writes.any?(&.field.value_type.kind.reference?)
                      "constructor arguments must match the sealed initializer formals"
                    else
                      "constructor requires matching Int32 fields and scalar forwarding"
                    end
          raise refusal("UnsupportedMethodConstruction", message, call_handle)
        end
        # Main has already checked the owner, but not a class that only
        # methods create.
        unless ProjectNativeInstanceConstructInstruction.supported_initializer?(klass, initializer.ir)
          raise refusal("UnsupportedInstanceClassProfile", "class must initialize every field once using Int32 or Bool parameters, strong references from parameters and self, or zero-filled Int32 arrays", call_handle)
        end
        if writes.any?(&.zero_fill?) && @core_bindings.try(&.int32_array_source_for?(@inventory)) != true
          raise refusal("UnsupportedArraySource", "array fields need the pinned Crystal StaticArray source", call_handle)
        end
        operations = [ProjectNativeInstanceIROperation.allocate_instance(result_id, call_handle)]
        writes.each_with_index do |write, index|
          value_id : Int32? = nil
          scalar : Int32 | ProjectNativeInstanceIRComputedArgument | Nil = nil
          if write.zero_fill?
            # The emitter fills the array inside the object. There is no value.
          elsif write.value_id == 0
            unless index == writes.size - 1 && write.field.value_type.same_type?(ProjectNativeInstanceValueType.reference(klass.type_key))
              raise refusal("UnsupportedMethodConstruction", constructor_message, call_handle)
            end
            value_id = result_id
          else
            unless write.value_id > 0 && write.value_id <= arguments.size &&
                   initializer_formals[write.value_id].value_type.same_type?(write.field.value_type)
              raise refusal("UnsupportedMethodConstruction", constructor_message, call_handle)
            end
            argument = arguments[write.value_id - 1]
            if argument.kind.var? && argument.children.empty? && (name = argument.name) &&
               (formal = parameters[name]?) && formal.value_type.same_type?(write.field.value_type)
              value_id = formal.value_id
            elsif argument.kind.var? && argument.children.empty? &&
                  (object = argument.name.try { |local| locals[local]? }) &&
                  ProjectNativeInstanceMethodIR.object_fits?(owners[object], write.field)
              # An earlier object of this method. All of them live equally long.
              value_id = object
            elsif write.field.value_type.kind.int32? && argument.kind.number_literal? &&
                  (payload = argument.integer_literal) && (payload.kind.decimal? || payload.kind.decimal_int32?)
              scalar = payload.int32_value || raise refusal("NonInt32Literal", "constructor literal must fit Int32", @inventory.bridge.to_hir(origin.ref(argument.ref)))
            elsif write.field.value_type.kind.bool? && (literal = ProjectNativeInt32BodySource.bool_literal(argument))
              scalar = literal
            elsif write.field.value_type.kind.int32? &&
                  (computed = lower_scalar_argument(origin, argument, parameters.values)).is_a?(ProjectNativeInstanceIRComputedArgument)
              scalar = computed
            else
              raise refusal("UnsupportedMethodConstruction", "constructor argument requires the exact typed parameter, an earlier local object of its class, a decimal Int32 literal, or one +, &+ or &- of literals and Int32 parameters", @inventory.bridge.to_hir(origin.ref(argument.ref)))
            end
          end
          operations << ProjectNativeInstanceIROperation.initialize_field(result_id, value_id, initializer.ir, write, scalar)
        end
        operations
      when ProjectNativeInstanceInitializerRejected
        raise refusal("InitializerRejected:#{initializer.code}", initializer.message, initializer.source)
      else
        raise refusal("UnsupportedMethodConstruction", "constructor lowering returned an unsupported result", call_handle)
      end
    end

    # Build each source node once, using a postorder stack to avoid depending
    # on the host stack for deeply nested source conditionals.
    private def lower_local_choice(
      origin : ProjectSourceOrigin,
      statement : SyntaxNode,
      source : ProjectHirNodeHandle,
      formals : Array(ProjectNativeInstanceIRFormal),
      locals : Hash(String, Int32),
      owners : Hash(Int32, ProjectNativeInstanceTypeKey),
      result_id : Int32,
    ) : ProjectNativeInstanceIROperation
      pending = [{statement, false}]
      results = [] of Tuple(ProjectNativeInstanceIROperation, ProjectNativeInstanceIRReferenceChoice?)
      bridge = @inventory.bridge
      until pending.empty?
        node, expanded = pending.pop
        handle = bridge.to_hir(origin.ref(node.ref))
        if ProjectNativeLocalChoiceSource.choice?(node)
          condition, yes, no = ProjectNativeLocalChoiceSource.parts(origin, node) ||
                               raise refusal("UnsupportedLocalAllocationCall", "local choice requires two explicit setter arms", handle)
          yes, no = no, yes if node.kind.unless?
          unless expanded
            pending << {node, true}
            pending << {no, false}
            pending << {yes, false}
            next
          end
          guard = ProjectNativeLocalChoiceSource.guard(condition, origin, formals) ||
                  raise refusal("UnsupportedLocalAllocationCall", "local choice requires an Int32 formal compared with a decimal Int32", handle)
          formal, threshold = guard
          condition_handle = bridge.to_hir(origin.ref(condition.ref))
          if message = @macro_call_admission.try(&.refusal_for_revision_call(origin.revision, origin.tree, condition))
            raise refusal("MacroAdmissionRefused", message, condition_handle)
          end
          comparison = @core_bindings.try(&.int32_greater_than_for(@inventory)) ||
                       raise refusal("UnresolvedOperatorBinding", "local choice requires authenticated signed Int32 comparison", condition_handle)
          else_op, else_choice = results.pop
          then_op, then_choice = results.pop
          then_call = then_op.scalar_call.not_nil!
          else_call = else_op.scalar_call.not_nil!
          unless then_call.reference_id && else_call.reference_id && then_call.target.same?(else_call.target) &&
                 then_op.receiver_id == else_op.receiver_id && then_call.argument == else_call.argument
            raise refusal("UnsupportedLocalAllocationCall", "local choice requires the same receiver, setter and literal", handle)
          end
          choice = ProjectNativeInstanceIRReferenceChoice.new(formal, else_call.reference_id.not_nil!, comparison,
            condition_handle, bridge.to_hir(origin.ref(yes.ref)), bridge.to_hir(origin.ref(no.ref)),
            threshold, then_call.reference_id.not_nil!, then_choice, else_choice)
          call = ProjectNativeInstanceIRCall.new(then_call.target, then_call.argument, nil, then_call.reference_id, choice)
          results << {ProjectNativeInstanceIROperation.call_int32(result_id, then_op.receiver_id.not_nil!, call, handle), choice}
        else
          operation = lower_local_call(origin, node, handle, formals, locals, owners, result_id)
          unless operation.scalar_call.try(&.reference_id)
            raise refusal("UnsupportedLocalAllocationCall", "local choice requires direct reference setters", handle)
          end
          results << {operation, nil}
        end
      end
      results.first.first
    end

    private def lower_local_call(
      origin : ProjectSourceOrigin,
      expression : SyntaxNode,
      expression_handle : ProjectHirNodeHandle,
      formals : Array(ProjectNativeInstanceIRFormal),
      locals : Hash(String, Int32),
      owners : Hash(Int32, ProjectNativeInstanceTypeKey),
      result_id : Int32,
    ) : ProjectNativeInstanceIROperation
      name = expression.name
      if several = ProjectNativeInstanceMethodIR.several_scalars_target(@inventory, origin.tree, expression, locals, owners)
        return lower_several_scalars(origin, expression, expression_handle, formals, several, result_id)
      end
      if expression.kind.call? && name && expression.call_form.try(&.receiver_parenthesized?) == true && expression.children.size == 3
        receiver, argument, _ = expression.children.map { |ref| origin.tree.resolve(ref) }
        receiver_id = receiver.name.try { |n| locals[n]? }
        reference_id, reference_class = ProjectNativeInstanceMethodIR.setter_argument(@method, argument.name, locals, owners) || {nil, nil}
        unless receiver.kind.var? && receiver.children.empty? && argument.kind.var? && argument.children.empty? &&
               receiver_id && reference_id && reference_class
          raise refusal("UnsupportedLocalAllocationCall", "reference store requires a fresh local receiver and a fresh local object or a reference parameter", expression_handle)
        end
        value = local_call_argument!(origin, expression)
        target = @inventory.resolve_method(owners[receiver_id], name, 2)
        unless target && !target.same?(@method) && ProjectNativeInstanceMethodIR.reference_int32_signature?(target)
          raise refusal("UnsupportedLocalAllocationCall", "expected an exact local reference setter", expression_handle)
        end
        unless ProjectNativeInstanceMethodIR.setter_accepts?(target, reference_class)
          raise refusal("UnsupportedLocalAllocationCall", "a local reference setter requires an object of its parameter's class", expression_handle)
        end
        if message = @macro_call_admission.try(&.refusal_for_revision_call(origin.revision, origin.tree, expression))
          raise refusal("MacroAdmissionRefused", message, expression_handle)
        end
        begin
          leaf = lower_target(target)
        rescue error : ProjectNativeInstanceIRRefusal
          raise ProjectNativeInstanceIRRefusal.new("UnsupportedLocalAllocationCall", "unsupported local reference setter: #{error.message}", error.source || expression_handle, [target] + error.call_path)
        end
        store = leaf.local_reference_setter || raise refusal("UnsupportedLocalAllocationCall", "reference setter must store one exact owner field and return a literal", expression_handle)
        return ProjectNativeInstanceIROperation.call_int32(result_id, receiver_id, ProjectNativeInstanceIRCall.new(leaf, value, nil, reference_id), expression_handle)
      end
      base = origin.tree.resolve(expression.children.first) unless expression.children.empty?
      arity = expression.children.size - 1
      unless name && base && ProjectNativeInstanceMethodIR.receiver_call?(expression) &&
             (arity == 1 || (arity == 0 && ProjectNativeInstanceMethodIR.receiver_call?(base)))
        raise refusal("UnsupportedLocalAllocationCall", "expected a scalar method call on the constructed local", expression_handle)
      end
      getters : Array(SyntaxNode)? = nil
      while ProjectNativeInstanceMethodIR.receiver_call?(base) && base.children.size <= 2 && base.name
        (getters ||= [] of SyntaxNode) << base
        base = origin.tree.resolve(base.children.first)
      end
      receiver_id = base.name.try { |n| locals[n]? }
      unless base.kind.var? && base.children.empty? && receiver_id
        detail = getters ? "getter receiver must be the exact constructed local" : "call the scalar method on the exact constructed local"
        raise refusal("UnsupportedLocalAllocationCall", detail, expression_handle)
      end
      projection : ProjectNativeInstanceIRProjectionPath? = nil
      target_owner = owners[receiver_id]
      if getters
        steps = [] of ProjectNativeInstanceIRProjection
        # Every constructor sets all links of its object, and a setter keeps
        # their classes. So the declared types are enough to read any chain.
        getters.reverse_each do |getter_call|
          getter_argument = local_call_argument!(origin, getter_call) if getter_call.children.size == 2
          getter = @inventory.resolve_method(target_owner, getter_call.name.not_nil!, getter_call.children.size - 1)
          unless getter && ProjectNativeInstanceMethodIR.reference_field_result_signature?(getter)
            raise refusal("UnsupportedLocalAllocationCall", "getter must return an exact nominal reference field", expression_handle)
          end
          if message = @macro_call_admission.try(&.refusal_for_revision_call(origin.revision, origin.tree, getter_call))
            raise refusal("MacroAdmissionRefused", message, expression_handle)
          end
          begin
            getter_ir = lower_target(getter)
          rescue error : ProjectNativeInstanceIRRefusal
            raise ProjectNativeInstanceIRRefusal.new("UnsupportedLocalAllocationCall", "unsupported reference getter: #{error.message}", error.source || expression_handle, [getter] + error.call_path)
          end
          field = getter_ir.reference_getter_read.try(&.field)
          unless field && (nominal = field.value_type.nominal_key)
            raise refusal("UnsupportedLocalAllocationCall", "getter must select a nominal reference field", expression_handle)
          end
          steps << ProjectNativeInstanceIRProjection.new(getter_ir, getter_argument, @inventory.bridge.to_hir(origin.ref(getter_call.ref)))
          target_owner = nominal
        end
        projection = ProjectNativeInstanceIRProjectionPath.new(steps)
      end
      argument = lower_scalar_argument!(origin, origin.tree.resolve(expression.children.last), formals) if arity == 1
      if message = @macro_call_admission.try(&.refusal_for_revision_call(origin.revision, origin.tree, expression))
        raise refusal("MacroAdmissionRefused", message, expression_handle)
      end
      target = @inventory.resolve_method(target_owner, name, arity)
      unless target && target.result_type.kind.int32? && target.parameters.all?(&.value_type.kind.int32?)
        detail = if projection
                   "the linked read requires an exact scalar method on the getter result"
                 else
                   "the local allocation call requires an exact scalar method of the object's class"
                 end
        raise refusal("UnsupportedLocalAllocationCall", detail, expression_handle)
      end
      leaf = lower_allocating_target(target, expression_handle, allow_allocation: projection.nil?)
      if projection && !leaf.projected_scalar_read
        raise refusal("UnsupportedLocalAllocationCall", "a method called on a linked object must compute its result from one field read", expression_handle)
      end
      several = ProjectNativeInstanceIRScalarArguments.new([] of ProjectNativeInstanceIRScalarArgument) if arity == 0
      ProjectNativeInstanceIROperation.call_int32(result_id, receiver_id, ProjectNativeInstanceIRCall.new(leaf, argument, projection, several: several), expression_handle)
    end

    private def lower_several_scalars(
      origin : ProjectSourceOrigin,
      expression : SyntaxNode,
      expression_handle : ProjectHirNodeHandle,
      formals : Array(ProjectNativeInstanceIRFormal),
      several : Tuple(Int32, ProjectNativeInstanceMethod),
      result_id : Int32,
    ) : ProjectNativeInstanceIROperation
      receiver_id, target = several
      arguments = Array(ProjectNativeInstanceIRScalarArgument).new(target.parameters.size) do |index|
        lower_scalar_argument!(origin, origin.tree.resolve(expression.children[index + 1]), formals)
      end
      if message = @macro_call_admission.try(&.refusal_for_revision_call(origin.revision, origin.tree, expression))
        raise refusal("MacroAdmissionRefused", message, expression_handle)
      end
      leaf = lower_allocating_target(target, expression_handle)
      call = ProjectNativeInstanceIRCall.new(leaf, arguments.first?, several: ProjectNativeInstanceIRScalarArguments.new(arguments))
      ProjectNativeInstanceIROperation.call_int32(result_id, receiver_id, call, expression_handle)
    end

    private def lower_scalar_argument!(
      origin : ProjectSourceOrigin,
      node : SyntaxNode,
      formals : Array(ProjectNativeInstanceIRFormal),
    ) : ProjectNativeInstanceIRScalarArgument
      argument = lower_scalar_argument(origin, node, formals)
      if argument.nil?
        raise refusal("NonInt32Literal", "the local allocation call requires a decimal Int32 literal, an Int32 parameter, or one +, &+ or &- of them", @inventory.bridge.to_hir(origin.ref(node.ref)))
      end
      argument
    end

    private def local_call_argument!(origin : ProjectSourceOrigin, expression : SyntaxNode) : Int32
      literal = origin.tree.resolve(expression.children.last)
      payload = literal.integer_literal
      unless literal.kind.number_literal? && payload && (payload.kind.decimal? || payload.kind.decimal_int32?) && (argument = payload.int32_value)
        raise refusal("NonInt32Literal", "the local allocation call requires a decimal Int32 literal", @inventory.bridge.to_hir(origin.ref(literal.ref)))
      end
      argument
    end

    private def refusal(code : String, message : String, source : ProjectHirNodeHandle? = nil) : ProjectNativeInstanceIRRefusal
      ProjectNativeInstanceIRRefusal.new(code, message, source)
    end
  end
end

require "./project_native_instance_int32_body"
