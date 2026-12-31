require "./project_native_instance_initializer_ir"
require "./project_native_instance_ir"
require "./project_native_instance_foreign_retention_source"
require "./project_native_instance_joined_thread_source"
require "./project_native_instance_output_ir"
require "../native/project_native_core_bindings"

module AdamasV2
  record ProjectNativeInstanceRootRef, slot : Int32
  record ProjectNativeInstanceResultRef, value_id : Int32
  record ProjectNativeInstanceScalarRef, value_id : Int32
  record ProjectNativeInstanceCounterArgument, value : Int32, source : ProjectHirNodeHandle
  alias ProjectNativeInstanceReference = ProjectNativeInstanceRootRef | ProjectNativeInstanceResultRef

  alias ProjectNativeInstanceOperand = Int32 | ProjectNativeInstanceReference | ProjectNativeInstanceScalarRef
  record ProjectNativeInstanceArgument, value : ProjectNativeInstanceOperand, source : ProjectHirNodeHandle

  abstract class ProjectNativeInstanceProgramInstruction
    getter source : ProjectHirNodeHandle

    protected def initialize(@source : ProjectHirNodeHandle)
    end
  end

  class ProjectNativeInstanceConstructInstruction < ProjectNativeInstanceProgramInstruction
    getter logical_object_id : Int32
    getter local_name : String
    getter klass : ProjectNativeInstanceClass
    getter initializer : ProjectNativeInstanceInitializerIR
    @initial_values : Array(Int32 | ProjectNativeInstanceRootRef)
    @argument_sources : Array(ProjectHirNodeHandle)
    getter call_source : ProjectHirNodeHandle

    protected def initialize(
      @logical_object_id : Int32,
      local_name : String,
      @klass : ProjectNativeInstanceClass,
      @initializer : ProjectNativeInstanceInitializerIR,
      initial_values : Array(Int32 | ProjectNativeInstanceRootRef),
      argument_sources : Array(ProjectHirNodeHandle),
      @call_source : ProjectHirNodeHandle,
      source : ProjectHirNodeHandle,
    )
      super(source)
      @local_name = String.new(local_name.to_slice)
      @initial_values = initial_values.dup
      @argument_sources = argument_sources.dup
    end

    protected def self.issue(
      logical_object_id : Int32,
      local_name : String,
      klass : ProjectNativeInstanceClass,
      initializer : ProjectNativeInstanceInitializerIR,
      initial_values : Array(Int32 | ProjectNativeInstanceRootRef),
      argument_sources : Array(ProjectHirNodeHandle),
      call_source : ProjectHirNodeHandle,
      source : ProjectHirNodeHandle,
    ) : ProjectNativeInstanceConstructInstruction
      new(logical_object_id, local_name, klass, initializer, initial_values, argument_sources, call_source, source)
    end

    def initial_values : Array(Int32 | ProjectNativeInstanceRootRef)
      @initial_values.dup
    end

    def argument_sources : Array(ProjectHirNodeHandle)
      @argument_sources.dup
    end

    def argument_source(index : Int32) : ProjectHirNodeHandle
      @argument_sources[index]
    end

    def initial_value : Int32 | ProjectNativeInstanceRootRef
      raise ArgumentError.new("constructor requires exactly one argument for this query") unless @initial_values.size == 1
      @initial_values.first
    end

    def argument_source : ProjectHirNodeHandle
      raise ArgumentError.new("constructor requires exactly one argument for this query") unless @argument_sources.size == 1
      @argument_sources.first
    end

    def self.constructor_call?(node : SyntaxNode) : Bool
      node.kind.call? && node.name == "new" && !node.children.empty? &&
        (node.call_form.try(&.receiver_parenthesized?) == true ||
          (node.children.size == 1 && node.call_form.try(&.receiver?) == true))
    end

    # Check each carrier independently. Writes must cover the exact layout
    # once and preserve source parameter positions, including in mixed records.
    def self.supported_initializer?(klass : ProjectNativeInstanceClass, ir : ProjectNativeInstanceInitializerIR) : Bool
      fields = klass.fields
      writes = ir.field_writes
      parameters = ir.method.parameters
      return false if fields.empty? || writes.size != fields.size || parameters.size > writes.size
      return false unless ir.klass.type_key.same_type?(klass.type_key)
      return false unless fields.all? { |field| field.value_type.scalar? || field.value_type.kind.reference? || field.value_type.kind.int32_array? }
      return false unless writes.map(&.field.index).uniq.size == fields.size
      writes.each_with_index.all? do |write, index|
        field = write.field
        next false unless field.index >= 0 && fields[field.index]?.try(&.same?(field)) &&
                          field.owner.same_type?(klass.type_key) && write.receiver_id == 0
        if parameter = parameters[index]?
          write.value_id == index + 1 && parameter.instance_variable &&
            parameter.name == field.name && parameter.value_type.same_type?(field.value_type)
        elsif field.value_type.kind.int32_array?
          write.zero_fill?
        else
          write.value_id == 0 && field.value_type.nominal_key.try(&.same_type?(klass.type_key)) == true
        end
      end
    end
  end

  class ProjectNativeInstanceAliasInstruction < ProjectNativeInstanceProgramInstruction
    getter local_name : String
    getter reference : ProjectNativeInstanceReference

    protected def initialize(local_name : String, @reference : ProjectNativeInstanceReference, source : ProjectHirNodeHandle)
      super(source)
      @local_name = String.new(local_name.to_slice)
    end

    protected def self.issue(local_name : String, reference : ProjectNativeInstanceReference, source : ProjectHirNodeHandle) : ProjectNativeInstanceAliasInstruction
      new(local_name, reference, source)
    end
  end

  class ProjectNativeInstanceInt32LiteralInstruction < ProjectNativeInstanceProgramInstruction
    getter result_id : Int32
    getter value : Int32

    protected def initialize(@result_id : Int32, @value : Int32, source : ProjectHirNodeHandle)
      super(source)
    end

    protected def self.issue(result_id : Int32, value : Int32, source : ProjectHirNodeHandle) : ProjectNativeInstanceInt32LiteralInstruction
      new(result_id, value, source)
    end
  end

  class ProjectNativeInstanceInvocation < ProjectNativeInstanceProgramInstruction
    getter result_id : Int32
    getter receiver : ProjectNativeInstanceReference
    getter method_ir : ProjectNativeInstanceMethodIR
    # Both are nil in a call without arguments.
    getter argument : ProjectNativeInstanceOperand?
    getter argument_source : ProjectHirNodeHandle?
    getter counter : ProjectNativeInstanceCounterArgument?
    @additional_arguments : Array(ProjectNativeInstanceArgument)?

    protected def initialize(
      @result_id : Int32,
      @receiver : ProjectNativeInstanceReference,
      @method_ir : ProjectNativeInstanceMethodIR,
      @argument : ProjectNativeInstanceOperand?,
      @argument_source : ProjectHirNodeHandle?,
      source : ProjectHirNodeHandle,
      @counter : ProjectNativeInstanceCounterArgument? = nil,
      additional_arguments : Array(ProjectNativeInstanceArgument)? = nil,
    )
      super(source)
      @additional_arguments = additional_arguments.try(&.dup)
    end

    protected def self.issue(
      result_id : Int32,
      receiver : ProjectNativeInstanceReference,
      method_ir : ProjectNativeInstanceMethodIR,
      argument : ProjectNativeInstanceOperand?,
      argument_source : ProjectHirNodeHandle?,
      source : ProjectHirNodeHandle,
      counter : ProjectNativeInstanceCounterArgument? = nil,
      additional_arguments : Array(ProjectNativeInstanceArgument)? = nil,
    ) : ProjectNativeInstanceInvocation
      new(result_id, receiver, method_ir, argument, argument_source, source, counter, additional_arguments)
    end

    def direct_reference_getter? : Bool
      ir = @method_ir
      self.class == ProjectNativeInstanceInvocation && ir.class == ProjectNativeInstanceMethodIR &&
        @argument.is_a?(Int32) && @counter.nil? && !ir.reference_getter_read.nil?
    end

    def inline_reference_producer? : Bool
      @method_ir.accepts_computed_arguments? || direct_reference_getter?
    end

    # Preserve the single-operand fast path. Tail counters have a separate
    # literal-only contract separate from ordinary factory arguments.
    def argument_count : Int32
      return 0 if @argument.nil?
      1 + (@additional_arguments.try(&.size) || 0)
    end

    def argument_at(index : Int32) : ProjectNativeInstanceOperand
      return additional_argument(index).value unless index == 0
      @argument || raise IndexError.new
    end

    def argument_source_at(index : Int32) : ProjectHirNodeHandle
      return additional_argument(index).source unless index == 0
      @argument_source || raise IndexError.new
    end

    private def additional_argument(index : Int32) : ProjectNativeInstanceArgument
      raise IndexError.new unless index > 0 && (arguments = @additional_arguments)
      arguments[index - 1]
    end
  end

  # Each factory call contributes one returned identity to main. Other objects
  # retained by the result stay in the method's allocation namespace.
  class ProjectNativeInstanceReturnedAllocation
    getter logical_object_id : Int32
    getter invocation : ProjectNativeInstanceInvocation
    getter operation : ProjectNativeInstanceIROperation

    protected def initialize(@logical_object_id, @invocation, @operation)
    end

    def initializer : ProjectNativeInstanceInitializerIR
      @invocation.method_ir.allocation_initialization(@operation).not_nil!.initializer.not_nil!
    end

    def klass : ProjectNativeInstanceClass
      initializer.klass
    end

    def call_source : ProjectHirNodeHandle
      @operation.source
    end
  end

  alias ProjectNativeInstanceReferenceAllocation = ProjectNativeInstanceConstructInstruction | ProjectNativeInstanceReturnedAllocation

  class ProjectNativeInstanceJoinedThreadInstruction < ProjectNativeInstanceProgramInstruction
    getter initialization_source : ProjectHirNodeHandle
    getter published_at : ProjectHirNodeHandle
    getter invocation : ProjectNativeInstanceInvocation
    getter getter_call : ProjectNativeInstanceInvocation?
    getter output_binding : ProjectNativeRootPutsCallSiteBinding

    protected def initialize(
      @initialization_source : ProjectHirNodeHandle,
      @published_at : ProjectHirNodeHandle,
      @invocation : ProjectNativeInstanceInvocation,
      @output_binding : ProjectNativeRootPutsCallSiteBinding,
      source : ProjectHirNodeHandle,
      @getter_call : ProjectNativeInstanceInvocation? = nil,
    )
      super(source)
    end

    protected def self.issue(
      initialization_source : ProjectHirNodeHandle,
      published_at : ProjectHirNodeHandle,
      invocation : ProjectNativeInstanceInvocation,
      output_binding : ProjectNativeRootPutsCallSiteBinding,
      source : ProjectHirNodeHandle,
      getter_call : ProjectNativeInstanceInvocation? = nil,
    ) : ProjectNativeInstanceJoinedThreadInstruction
      new(initialization_source, published_at, invocation, output_binding, source, getter_call)
    end

    def capture : ProjectNativeInstanceInvocation
      getter_call || invocation
    end
  end

  class ProjectNativeInstanceForeignRetentionInstruction < ProjectNativeInstanceProgramInstruction
    getter borrowed : ProjectNativeInstanceRootRef
    getter retained : ProjectNativeInstanceRootRef
    getter borrowed_at : ProjectHirNodeHandle
    getter acquired_at : ProjectHirNodeHandle
    getter empty_read_at : ProjectHirNodeHandle?
    getter retained_at : ProjectHirNodeHandle
    getter retrieved_at : ProjectHirNodeHandle
    getter released_at : ProjectHirNodeHandle

    protected def initialize(
      @borrowed : ProjectNativeInstanceRootRef,
      @retained : ProjectNativeInstanceRootRef,
      @borrowed_at : ProjectHirNodeHandle,
      @acquired_at : ProjectHirNodeHandle,
      @empty_read_at : ProjectHirNodeHandle?,
      @retained_at : ProjectHirNodeHandle,
      @retrieved_at : ProjectHirNodeHandle,
      @released_at : ProjectHirNodeHandle,
      source : ProjectHirNodeHandle,
    )
      super(source)
    end

    protected def self.issue(
      borrowed : ProjectNativeInstanceRootRef,
      retained : ProjectNativeInstanceRootRef,
      borrowed_at : ProjectHirNodeHandle,
      acquired_at : ProjectHirNodeHandle,
      empty_read_at : ProjectHirNodeHandle?,
      retained_at : ProjectHirNodeHandle,
      retrieved_at : ProjectHirNodeHandle,
      released_at : ProjectHirNodeHandle,
      source : ProjectHirNodeHandle,
    ) : ProjectNativeInstanceForeignRetentionInstruction
      new(borrowed, retained, borrowed_at, acquired_at, empty_read_at, retained_at, retrieved_at, released_at, source)
    end
  end

  class ProjectNativeInstanceCheckedAddInstruction < ProjectNativeInstanceProgramInstruction
    getter result_id : Int32
    getter left_value_id : Int32
    getter right_value_id : Int32
    getter binding : ProjectNativeCoreBinding

    protected def initialize(
      @result_id : Int32,
      @left_value_id : Int32,
      @right_value_id : Int32,
      @binding : ProjectNativeCoreBinding,
      source : ProjectHirNodeHandle,
    )
      super(source)
    end

    protected def self.issue(
      result_id : Int32,
      left_value_id : Int32,
      right_value_id : Int32,
      binding : ProjectNativeCoreBinding,
      source : ProjectHirNodeHandle,
    ) : ProjectNativeInstanceCheckedAddInstruction
      new(result_id, left_value_id, right_value_id, binding, source)
    end
  end

  class ProjectNativeInstancePutsInstruction < ProjectNativeInstanceProgramInstruction
    getter argument_value_id : Int32
    getter argument_source : ProjectHirNodeHandle
    getter binding : ProjectNativeRootPutsCallSiteBinding

    protected def initialize(
      @argument_value_id : Int32,
      @argument_source : ProjectHirNodeHandle,
      @binding : ProjectNativeRootPutsCallSiteBinding,
      source : ProjectHirNodeHandle,
    )
      super(source)
    end

    protected def self.issue(
      argument_value_id : Int32,
      argument_source : ProjectHirNodeHandle,
      binding : ProjectNativeRootPutsCallSiteBinding,
      source : ProjectHirNodeHandle,
    ) : ProjectNativeInstancePutsInstruction
      new(argument_value_id, argument_source, binding, source)
    end
  end

  class ProjectNativeInstanceProgram
    getter inventory : ProjectNativeInstanceInventory
    getter core_bindings : ProjectNativeCoreBindingSet
    getter foreign_retention : ProjectNativeInstanceForeignRetentionInstruction? = nil
    @instructions : Array(ProjectNativeInstanceProgramInstruction)
    @require_order : Array(SourceUnitKey)
    @method_irs : Array(ProjectNativeInstanceMethodIR)
    @method_indices : Hash(ProjectNativeInstanceMethod, Int32)
    @returned_allocations : Array(ProjectNativeInstanceReturnedAllocation)

    private def initialize(
      @inventory : ProjectNativeInstanceInventory,
      @core_bindings : ProjectNativeCoreBindingSet,
      instructions : Array(ProjectNativeInstanceProgramInstruction),
      require_order : Array(SourceUnitKey),
      reference_methods : Array(ProjectNativeInstanceMethodIR),
      contracts : Array(ProjectNativeInstanceMethodIR),
    )
      @instructions = instructions.dup
      @require_order = require_order.dup
      @method_irs = [] of ProjectNativeInstanceMethodIR
      validate!
      @method_irs = seal_method_graph!(reference_methods, contracts)
      @method_indices = {} of ProjectNativeInstanceMethod => Int32
      @method_irs.each_with_index { |ir, index| @method_indices[ir.method] = index }

      # Only a statically known return extends the dense logical ID space.
      # A runtime choice identifies a slot in the invocation's range instead.
      @returned_allocations = [] of ProjectNativeInstanceReturnedAllocation
      first_id = @instructions.count(&.is_a?(ProjectNativeInstanceConstructInstruction))
      @instructions.each do |call|
        next unless call.is_a?(ProjectNativeInstanceInvocation)
        next unless object = call.method_ir.returned_local_allocation
        @returned_allocations << ProjectNativeInstanceReturnedAllocation.new(first_id + @returned_allocations.size, call, object)
      end
    end

    protected def self.issue(
      inventory : ProjectNativeInstanceInventory,
      core_bindings : ProjectNativeCoreBindingSet,
      instructions : Array(ProjectNativeInstanceProgramInstruction),
      require_order : Array(SourceUnitKey),
      reference_methods : Array(ProjectNativeInstanceMethodIR) = [] of ProjectNativeInstanceMethodIR,
      contracts : Array(ProjectNativeInstanceMethodIR) = [] of ProjectNativeInstanceMethodIR,
    ) : ProjectNativeInstanceProgram
      new(inventory, core_bindings, instructions, require_order, reference_methods, contracts)
    end

    def instructions : Array(ProjectNativeInstanceProgramInstruction)
      @instructions.dup
    end

    def require_order : Array(SourceUnitKey)
      @require_order.dup
    end

    def method_irs : Array(ProjectNativeInstanceMethodIR)
      @method_irs.dup
    end

    protected def method_index?(method : ProjectNativeInstanceMethod) : Int32?
      @method_indices[method]?
    end

    protected def method_ir_at(index : Int32) : ProjectNativeInstanceMethodIR
      @method_irs[index]
    end

    def constructions : Array(ProjectNativeInstanceConstructInstruction)
      @instructions.compact_map { |item| item.as?(ProjectNativeInstanceConstructInstruction) }
    end

    def returned_allocations : Array(ProjectNativeInstanceReturnedAllocation)
      @returned_allocations.dup
    end

    def reference_allocations : Array(ProjectNativeInstanceReferenceAllocation)
      Array(ProjectNativeInstanceReferenceAllocation).new.concat(constructions).concat(@returned_allocations)
    end

    def aliases : Array(ProjectNativeInstanceAliasInstruction)
      @instructions.compact_map { |item| item.as?(ProjectNativeInstanceAliasInstruction) }
    end

    def additions : Array(ProjectNativeInstanceCheckedAddInstruction)
      @instructions.compact_map { |item| item.as?(ProjectNativeInstanceCheckedAddInstruction) }
    end

    def invocations : Array(ProjectNativeInstanceInvocation)
      @instructions.compact_map { |item| item.as?(ProjectNativeInstanceInvocation) }
    end

    def joined_thread : ProjectNativeInstanceJoinedThreadInstruction?
      @instructions.find(&.is_a?(ProjectNativeInstanceJoinedThreadInstruction)).as?(ProjectNativeInstanceJoinedThreadInstruction)
    end

    def outputs : Array(ProjectNativeInstancePutsInstruction)
      @instructions.compact_map { |item| item.as?(ProjectNativeInstancePutsInstruction) }
    end

    # Logical identities stay unique across virtualization and physical
    # slot reuse. The backend alone determines the table capacity.
    def root_slot_count : Int32
      constructions.size + invocations.sum { |call| call.method_ir.root_slot_count }
    end

    def instance_classes : Array(ProjectNativeInstanceClass)
      result = [] of ProjectNativeInstanceClass
      seen = Set(ProjectNativeInstanceTypeKey).new
      @instructions.each do |item|
        next unless item.is_a?(ProjectNativeInstanceConstructInstruction)
        result << item.klass if seen.add?(item.klass.type_key)
      end
      # Follow the classes of main with those that only methods create.
      @method_irs.each do |ir|
        ir.each_allocation { |_, klass| result << klass if seen.add?(klass.type_key) }
      end
      # An unused contract can be the only mention of its receiver class.
      # Append those owners without renumbering any constructed class.
      @method_irs.each do |ir|
        if ir.method.no_alloc? && seen.add?(ir.method.owner)
          result << @inventory.class_for_path(ir.method.owner.qualified_path, ir.method.owner.kind).not_nil!
        end
      end
      result
    end

    def field_carriers_for(klass : ProjectNativeInstanceClass) : Array(ProjectNativeInstanceTypeKind)
      raise ArgumentError.new("layout request class is outside the exact program inventory") unless instance_classes.any? { |candidate| candidate.type_key.same_type?(klass.type_key) }
      klass.fields.map(&.value_type.kind)
    end

    private def validate! : Nil
      raise ArgumentError.new("instance program requires exact inventory and authenticated core bindings") unless @inventory.class == ProjectNativeInstanceInventory &&
                                                                                                                  @core_bindings.class == ProjectNativeCoreBindingSet
      origins = @inventory.bridge.source_origins
      raise ArgumentError.new("require traversal must cover every sealed source unit exactly once") unless @require_order.size == origins.origin_count && @require_order.uniq.size == origins.origin_count &&
                                                                                                           @require_order.last? == origins.root_origin.unit_key &&
                                                                                                           @require_order.all? { |unit| origins.origin_for(unit) != nil }

      construction_sources = {} of NodeRef => Bool
      objects = {} of Int32 => ProjectNativeInstanceClass
      locals = {} of String => ProjectNativeInstanceReference
      reference_results = {} of Int32 => ProjectNativeInstanceInvocation
      # A Bool result can only be printed, so it stays out of the Int32 values.
      value_sources = {} of Int32 => ProjectHirNodeHandle
      bool_sources = {} of Int32 => ProjectHirNodeHandle
      previous_span : SourceSpan? = nil
      next_value_id = 0
      next_object_id = 0
      output_count = 0
      thread_seen = false
      foreign_library = ProjectNativeInstanceForeignRetentionSource.root_library(origins.root_origin.tree)

      @instructions.each_with_index do |instruction, index|
        # Main is straight-line. The next instruction either follows its
        # predecessor or completes a strictly enclosing call, add or binding.
        # Include allocations and output so neither can cross argument effects.
        raise ArgumentError.new("instruction must belong to the root source") unless root_source?(instruction.source)
        current = @inventory.bridge.hir_snapshot.resolve(instruction.source).span
        if previous = previous_span
          follows = previous.end_byte <= current.start_byte
          encloses = current.start_byte <= previous.start_byte && current.end_byte >= previous.end_byte &&
                     (current.start_byte < previous.start_byte || current.end_byte > previous.end_byte)
          raise ArgumentError.new("instructions must be evaluated in source order") unless follows || encloses
        end
        previous_span = current
        case instruction
        when ProjectNativeInstanceConstructInstruction
          raise ArgumentError.new("constructed object ids must be dense source-order ids") unless instruction.logical_object_id == next_object_id
          @inventory.authenticate_type!(instruction.klass.type_key)
          source_ref = instruction.source.source_ref.node_ref
          call_ref = instruction.call_source.source_ref.node_ref
          if construction_sources.has_key?(source_ref) || construction_sources.has_key?(call_ref)
            raise ArgumentError.new("constructor source cannot be executed twice")
          end
          construction_sources[source_ref] = true
          construction_sources[call_ref] = true
          unless instruction.initializer.inventory.same?(@inventory) &&
                 ProjectNativeInstanceConstructInstruction.supported_initializer?(instruction.klass, instruction.initializer)
            raise ArgumentError.new("initializer must write every exact supported field once")
          end
          values = instruction.initial_values
          sources = instruction.argument_sources
          writes = instruction.initializer.field_writes
          unless values.size == instruction.initializer.method.parameters.size && sources.size == values.size
            raise ArgumentError.new("constructor operands must match initializer arity")
          end
          assignment = @inventory.bridge.hir_snapshot.resolve(instruction.source)
          native_assignment = @inventory.bridge.source_origins.resolve(@inventory.bridge.to_native(instruction.source))
          call = @inventory.bridge.hir_snapshot.resolve(instruction.call_source)
          native_call = @inventory.bridge.source_origins.resolve(@inventory.bridge.to_native(instruction.call_source))
          unless root_source?(instruction.source) && root_source?(instruction.call_source) &&
                 assignment.kind.assign? && assignment.children.size == 2 &&
                 assignment.children.last == instruction.call_source.source_ref.node_ref &&
                 native_assignment.node.ref == instruction.source.source_ref.node_ref &&
                 native_call.node.ref == instruction.call_source.source_ref.node_ref &&
                 native_assignment.origin.unit_key == native_call.origin.unit_key &&
                 ProjectNativeInstanceConstructInstruction.constructor_call?(call) &&
                 call.children.size == sources.size + 1 &&
                 ProjectNativeInstanceConstructInstruction.constructor_call?(native_call.node) &&
                 native_call.node.children.size == sources.size + 1 &&
                 constructor_path_matches?(native_call.origin, native_call.node, instruction.klass) &&
                 inventory_class_is_exact?(instruction.klass)
            raise ArgumentError.new("construction instruction must preserve its local and exact class call")
          end
          sources.each_with_index do |source, argument_index|
            native_argument = @inventory.bridge.source_origins.resolve(@inventory.bridge.to_native(source))
            unless root_source?(source) && native_argument.origin.unit_key == native_call.origin.unit_key &&
                   call.children[argument_index + 1] == source.source_ref.node_ref &&
                   native_call.node.children[argument_index + 1] == native_argument.node.ref &&
                   native_argument.node.ref == source.source_ref.node_ref
              raise ArgumentError.new("constructor arguments must preserve exact source order")
            end
            argument = unwrap_source_node(source)
            field = writes[argument_index].field
            value = values[argument_index]
            matches = case value
                      when Int32
                        payload = argument.integer_literal
                        if field.value_type.kind.bool?
                          ProjectNativeInt32BodySource.bool_literal(argument) == value
                        else
                          field.value_type.kind.int32? && argument.kind.number_literal? && payload && payload.kind.decimal? &&
                            !payload.raw_spelling.ends_with?("_i64") && argument.value.try(&.to_i32?) == value
                        end
                      when ProjectNativeInstanceRootRef
                        target = field.value_type.nominal_key
                        argument.kind.var? && argument.name && locals[argument.name]? == value && target &&
                          objects[value.slot]?.try(&.type_key.same_type?(target)) == true
                      end
            raise ArgumentError.new("constructor operand differs from its exact source value or field type") unless matches
          end
          target_node = native_assignment.origin.tree.resolve(native_assignment.node.children.first)
          raise ArgumentError.new("constructor local name differs from source assignment") unless target_node.kind.var? && target_node.name == instruction.local_name
          objects[instruction.logical_object_id] = instruction.klass
          locals[instruction.local_name] = ProjectNativeInstanceRootRef.new(instruction.logical_object_id)
          next_object_id += 1
        when ProjectNativeInstanceAliasInstruction
          assignment = @inventory.bridge.hir_snapshot.resolve(instruction.source)
          native = @inventory.bridge.source_origins.resolve(@inventory.bridge.to_native(instruction.source))
          raise ArgumentError.new("alias instruction must preserve the exact local assignment") unless root_source?(instruction.source) &&
                                                                                                       assignment.kind.assign? && assignment.children.size == 2
          target = native.origin.tree.resolve(assignment.children.first)
          value = native.origin.tree.resolve(assignment.children.last)
          reference = instruction.reference
          source_matches = if value.kind.var? && value.name
                             locals[value.name]? == reference
                           elsif reference.is_a?(ProjectNativeInstanceResultRef)
                             reference_results[reference.value_id]?.try(&.source.source_ref.node_ref) == transparent_ref(native.origin.tree, value.ref)
                           else
                             false
                           end
          unless target.kind.var? && target.name == instruction.local_name && source_matches
            raise ArgumentError.new("object binding must preserve the exact source local or reference call result")
          end
          locals[instruction.local_name] = reference
        when ProjectNativeInstanceInt32LiteralInstruction
          raise ArgumentError.new("literal result id must match its nonnegative SSA position") unless instruction.result_id >= 0 && instruction.result_id == next_value_id
          node = @inventory.bridge.hir_snapshot.resolve(instruction.source)
          raise ArgumentError.new("literal instruction differs from its source Int32 literal") unless root_source?(instruction.source) &&
                                                                                                      node.kind.number_literal? && node.value.try(&.to_i32?) == instruction.value
          value_sources[instruction.result_id] = instruction.source
          next_value_id += 1
        when ProjectNativeInstanceInvocation
          raise ArgumentError.new("receiver call result id must match its nonnegative SSA position") unless instruction.result_id >= 0 && instruction.result_id == next_value_id
          validate_invocation!(instruction, objects, locals, reference_results, value_sources: value_sources)
          case instruction.method_ir.method.result_type.kind
          when .reference? then reference_results[instruction.result_id] = instruction
          when .bool?      then bool_sources[instruction.result_id] = instruction.source
          else                  value_sources[instruction.result_id] = instruction.source
          end
          next_value_id += 1
        when ProjectNativeInstanceJoinedThreadInstruction
          raise ArgumentError.new("program admits one joined thread") if thread_seen
          invocation = instruction.invocation
          capture = instruction.capture
          unless ProjectNativeInstanceJoinedThreadSource.capture_compatible?(
                   capture.receiver, capture.method_ir.method.owner, objects, reference_results)
            raise ArgumentError.new("joined thread capture requires a main construction or returned allocation, optionally through getters or forwarding")
          end
          # Worker SSA IDs have no relationship to main's reference results.
          worker_results = {} of Int32 => ProjectNativeInstanceInvocation
          if getter_call = instruction.getter_call
            validate_invocation!(getter_call, objects, locals, reference_results)
            unless getter_call.result_id == 0 && getter_call.direct_reference_getter? &&
                   invocation.result_id == 1 && invocation.receiver == ProjectNativeInstanceResultRef.new(0)
              raise ArgumentError.new("joined thread requires one direct read-only reference getter")
            end
            worker_results[0] = getter_call
            validate_invocation!(invocation, objects, locals, worker_results, getter_call)
          else
            validate_invocation!(invocation, objects, locals, reference_results)
          end
          receiver = invocation.receiver
          owner = reference_owner(receiver, objects, instruction.getter_call ? worker_results : reference_results)
          klass = owner && @inventory.class_for_path(owner.qualified_path, owner.kind)
          unless klass && (instruction.getter_call || invocation.result_id == 0) &&
                 ProjectNativeInstanceJoinedThreadSource.worker_compatible?(invocation, klass)
            raise ArgumentError.new("joined thread requires an immutable scalar instance call")
          end
          validate_joined_thread_source!(instruction, index)
          thread_seen = true
          output_count += 1
        when ProjectNativeInstanceForeignRetentionInstruction
          unless foreign_library && @foreign_retention.nil?
            raise ArgumentError.new("program requires exactly one declared foreign-retention region")
          end
          validate_foreign_retention_source!(instruction, foreign_library, locals)
          @foreign_retention = instruction
        when ProjectNativeInstanceCheckedAddInstruction
          raise ArgumentError.new("checked-add result id must match its nonnegative SSA position") unless instruction.result_id >= 0 && instruction.result_id == next_value_id
          left = value_sources[instruction.left_value_id]? if instruction.left_value_id >= 0
          right = value_sources[instruction.right_value_id]? if instruction.right_value_id >= 0
          raise ArgumentError.new("checked-add operands must be previously defined") unless left && right
          unless instruction.left_value_id < instruction.right_value_id && instruction.right_value_id == instruction.result_id - 1
            raise ArgumentError.new("checked-add operands must be evaluated once in source order")
          end
          raise ArgumentError.new("checked-add requires the exact checked Int32 core authority") unless instruction.binding.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32CheckedAdd)
          node = @inventory.bridge.hir_snapshot.resolve(instruction.source)
          native = @inventory.bridge.source_origins.resolve(@inventory.bridge.to_native(instruction.source))
          raise ArgumentError.new("checked-add and operand values must belong to the root program unit") unless root_source?(instruction.source) && root_source?(left.not_nil!) && root_source?(right.not_nil!)
          left_ref = transparent_ref(native.origin.tree, node.children.first)
          right_ref = transparent_ref(native.origin.tree, node.children.last)
          raise ArgumentError.new("checked-add source operands differ from the exact ordered SSA sources") unless node.kind.call? && node.name == "+" && node.call_form.try(&.operator?) == true &&
                                                                                                                  node.children.size == 2 && left.not_nil!.source_ref.node_ref == left_ref &&
                                                                                                                  right.not_nil!.source_ref.node_ref == right_ref
          value_sources[instruction.result_id] = instruction.source
          next_value_id += 1
        when ProjectNativeInstancePutsInstruction
          output_count += 1
          printed = instruction.binding.argument_kind.bool? ? bool_sources : value_sources
          argument_source = printed[instruction.argument_value_id]? if instruction.argument_value_id >= 0
          raise ArgumentError.new("puts argument must reference a previously computed value of its own type") unless argument_source
          raise ArgumentError.new("puts binding differs from the exact output argument and core resolver") unless instruction.binding.authorized_for?(@inventory, @core_bindings, instruction.source, instruction.argument_source) &&
                                                                                                                  transparent_ref(@inventory.bridge.source_origins.root_origin.tree, instruction.argument_source.source_ref.node_ref) ==
                                                                                                                    argument_source.not_nil!.source_ref.node_ref
        else
          raise ArgumentError.new("unknown program instruction class")
        end
      end

      if foreign_library && @foreign_retention.nil?
        raise ArgumentError.new("foreign library requires its exact source-owned retention region")
      end
      unless next_object_id > 0 && (thread_seen || !invocations.empty?) && output_count > 0
        raise ArgumentError.new("program requires at least one construction, receiver call, and output")
      end
    end

    private def validate_invocation!(
      instruction : ProjectNativeInstanceInvocation,
      objects : Hash(Int32, ProjectNativeInstanceClass),
      locals : Hash(String, ProjectNativeInstanceReference),
      reference_results : Hash(Int32, ProjectNativeInstanceInvocation),
      receiver_call : ProjectNativeInstanceInvocation? = nil,
      value_sources : Hash(Int32, ProjectHirNodeHandle)? = nil,
    ) : Nil
      method = instruction.method_ir.method
      parameters = method.parameters
      arity = parameters.size
      counter = instruction.counter
      operands_match = if instruction.method_ir.reference_tail
                         !counter.nil? && arity == 2 && instruction.argument_count == 1
                       else
                         counter.nil? && arity == instruction.argument_count &&
                           (arity == 1 || !instruction.method_ir.allocation.nil? || instruction.method_ir.int32_body?)
                       end
      receiver_owner = reference_owner(instruction.receiver, objects, reference_results)
      unless receiver_owner && method.owner.same_type?(receiver_owner) && instruction.method_ir.inventory.same?(@inventory) &&
             @inventory.resolve_method(method.owner, method.name, arity).try(&.same?(method)) &&
             operands_match
        raise ArgumentError.new("receiver call must use exact owner and method IR from this inventory")
      end
      call = @inventory.bridge.hir_snapshot.resolve(instruction.source)
      native = @inventory.bridge.source_origins.resolve(@inventory.bridge.to_native(instruction.source))
      unless root_source?(instruction.source) &&
             ProjectNativeInstanceMethodIR.receiver_call?(call) && call.name == method.name && call.children.size == arity + 1
        raise ArgumentError.new("receiver call differs from exact source call")
      end
      receiver_node = native.origin.tree.resolve(call.children.first)
      if value_sources && receiver_node.kind.expressions_paren?
        receiver_node = native.origin.tree.resolve(transparent_ref(native.origin.tree, receiver_node.ref))
      end
      previous_computed_id : Int32? = nil
      receiver_matches = if receiver_call
                           receiver_handle = @inventory.bridge.to_hir(native.origin.ref(receiver_node.ref))
                           receiver_handle.source_ref == receiver_call.source.source_ref &&
                             instruction.receiver == ProjectNativeInstanceResultRef.new(receiver_call.result_id)
                         elsif value_sources && receiver_node.kind.call? && (reference = instruction.receiver).is_a?(ProjectNativeInstanceResultRef)
                           producer = reference_results[reference.value_id]?
                           if producer && producer.inline_reference_producer?
                             previous_computed_id = producer.result_id
                             producer.source.source_ref.node_ref == receiver_node.ref &&
                               producer.result_id < instruction.result_id
                           else
                             false
                           end
                         else
                           receiver_node.kind.var? && receiver_node.name && locals[receiver_node.name]? == instruction.receiver
                         end
      unless receiver_matches
        if value_sources && receiver_node.kind.call?
          raise ArgumentError.new("chained receiver differs from its exact source call")
        end
        raise ArgumentError.new("receiver call differs from exact source local")
      end
      instruction.argument_count.times do |index|
        source = instruction.argument_source_at(index)
        native_argument = @inventory.bridge.source_origins.resolve(@inventory.bridge.to_native(source))
        unless root_source?(source) && native.origin.tree.same?(native_argument.origin.tree) &&
               call.children[index + 1] == native_argument.node.ref
          raise ArgumentError.new("receiver call differs from exact source call")
        end
        argument_node = unwrap_source_node(source)
        argument_type = parameters[index].value_type
        argument = instruction.argument_at(index)
        argument_matches = if argument.is_a?(Int32) && argument_type.kind.bool?
                             argument_node.kind.bool_literal? && argument == (argument_node.value == "true" ? 1 : 0)
                           elsif argument.is_a?(Int32)
                             payload = argument_node.integer_literal
                             argument_type.kind.int32? && argument_node.kind.number_literal? && payload &&
                               payload.kind.decimal? && !payload.raw_spelling.ends_with?("_i64") &&
                               argument_node.value.try(&.to_i32?) == argument
                           elsif argument.is_a?(ProjectNativeInstanceReference) && argument_node.kind.var?
                             # A saved result can be reused long after its producer ran.
                             owner = reference_owner(argument, objects, reference_results)
                             expected = argument_type.nominal_key
                             owner && expected && owner.same_type?(expected) &&
                               argument_node.name && locals[argument_node.name]? == argument
                           elsif argument.is_a?(ProjectNativeInstanceScalarRef) || argument.is_a?(ProjectNativeInstanceResultRef)
                             id = argument.value_id
                             ordered = id >= 0 && id < instruction.result_id &&
                                       (previous_computed_id.nil? || id > previous_computed_id.not_nil!)
                             previous_computed_id = id
                             producer_source = if argument.is_a?(ProjectNativeInstanceScalarRef)
                                                 value_sources.try(&.[id]?) if argument_type.kind.int32?
                                               elsif producer = reference_results[id]?
                                                 if producer.method_ir.method.result_type.same_type?(argument_type) &&
                                                    producer.inline_reference_producer?
                                                   producer.source
                                                 end
                                               end
                             value_sources && instruction.method_ir.accepts_computed_arguments? && ordered &&
                               producer_source && argument_node.ref == producer_source.source_ref.node_ref
                           end
        raise ArgumentError.new("receiver call differs from exact source argument") unless argument_matches
      end
      if previous_computed_id && previous_computed_id != instruction.result_id - 1
        raise ArgumentError.new("receiver and computed arguments must be evaluated once in source order")
      end
      if counter
        unless root_source?(counter.source) && call.children[2] == counter.source.source_ref.node_ref &&
               ProjectNativeInstanceReferenceTailSource.literal(unwrap_source_node(counter.source)) == counter.value
          raise ArgumentError.new("receiver call differs from exact source counter")
        end
      end
    end

    private def seal_method_graph!(
      reference_methods : Array(ProjectNativeInstanceMethodIR),
      contracts : Array(ProjectNativeInstanceMethodIR),
    ) : Array(ProjectNativeInstanceMethodIR)
      expected = @inventory.no_alloc_methods
      unless contracts.map(&.method) == expected
        raise ArgumentError.new("instance method contracts differ from the sealed inventory")
      end
      calls = invocations
      if thread = joined_thread
        calls << thread.invocation
        if getter_call = thread.getter_call
          calls << getter_call
        end
      end
      # Main and another method can lower one allocating method separately.
      # Its callers from main name the catalog body by identity.
      entries = calls.map(&.method_ir) + contracts
      invoked = entries.to_h { |ir| {ir.method, ir} }
      roots = [] of ProjectNativeInstanceMethodIR
      visited = Set(ProjectNativeInstanceMethod).new
      entries.each do |entry|
        roots << entry
        # A target contributes its own calls. The IR tree is finite, and each
        # declaration is expanded once.
        pending = [entry]
        while ir = pending.pop?
          next unless visited.add?(ir.method)
          ir.operations.each do |operation|
            if edge = operation.scalar_call
              edge.projection.try(&.each { |step| roots << step.target })
              target = edge.target
            elsif factory = operation.factory_call
              target = factory.target
            elsif inner = operation.inner_call
              target = inner.target
            else
              next
            end
            target = invoked[target.method]? || target if target.allocation
            pending << target
            roots << target
          end
        end
      end
      available = {} of ProjectNativeInstanceMethod => ProjectNativeInstanceMethodIR
      (roots + reference_methods).each do |ir|
        method = ir.method
        unless ir.inventory.same?(@inventory) && @inventory.resolve_method(method.owner, method.name, method.parameters.size).try(&.same?(method))
          raise ArgumentError.new("method graph contains an IR outside its exact inventory")
        end
        if ir.reference_tail && (previous = available[method]?) && !previous.same?(ir)
          # Separate local lowerings may issue the same source-authenticated
          # literal setter. Its entire effect is one store and one literal;
          # recursive tails still require a single graph identity.
          a = previous.local_reference_setter
          b = ir.local_reference_setter
          unless a && b && a.field.same?(b.field) && a.source.source_ref == b.source.source_ref &&
                 previous.reference_tail.not_nil!.base_value == ir.reference_tail.not_nil!.base_value &&
                 previous.reference_tail.not_nil!.base_source.source_ref == ir.reference_tail.not_nil!.base_source.source_ref
            raise ArgumentError.new("reference method graph has multiple IRs for one declaration")
          end
        end
        available[method] ||= ir
      end

      methods = roots.uniq(&.method)
      seen = methods.map(&.method).to_set
      index = 0
      while index < methods.size
        ir = methods[index]
        index += 1
        next unless edge = ir.reference_tail.try(&.call)
        target = available[edge.target]?
        unless target && target.reference_tail
          raise ArgumentError.new("reference tail target is missing from its sealed method graph")
        end
        methods << target if seen.add?(edge.target)
      end
      unless reference_methods.all? { |ir| ir.reference_tail && seen.includes?(ir.method) }
        raise ArgumentError.new("extra method IRs must be reachable reference tail methods")
      end
      methods
    end

    private def validate_joined_thread_source!(instruction : ProjectNativeInstanceJoinedThreadInstruction, position : Int32) : Nil
      bridge = @inventory.bridge
      tree = bridge.source_origins.root_origin.tree
      binding = instruction.output_binding
      unless root_source?(instruction.initialization_source) && root_source?(instruction.source) && binding.argument_kind.int32? &&
             binding.authorized_for?(@inventory, @core_bindings, binding.source, binding.argument_source)
        raise ArgumentError.new("joined thread requires exact root source and output authority")
      end
      initialization = bridge.hir_snapshot.resolve(instruction.initialization_source)
      join = bridge.hir_snapshot.resolve(instruction.source)
      output = bridge.hir_snapshot.resolve(binding.source)
      source = ProjectNativeInstanceJoinedThreadSource.resolve(tree, initialization, join, output)
      unless source && root_source?(instruction.published_at) &&
             source.create.ref == bridge.hir_snapshot.resolve(instruction.published_at).ref &&
             source.invocation.ref == instruction.invocation.source.source_ref.node_ref &&
             source.output_argument.ref == binding.argument_source.source_ref.node_ref
        raise ArgumentError.new("joined thread differs from the exact source region")
      end
      @instructions.each_with_index do |other, index|
        next if index == position
        span = bridge.hir_snapshot.resolve(other.source).span
        ordered = index < position ? span.end_byte <= initialization.span.start_byte : span.start_byte >= output.span.end_byte
        raise ArgumentError.new("joined thread instruction is outside its source order") unless ordered
      end
      unless @core_bindings.root_thread_source_for?(@inventory)
        raise ArgumentError.new("joined thread requires pinned ::Thread authority")
      end
    end

    private def validate_foreign_retention_source!(
      instruction : ProjectNativeInstanceForeignRetentionInstruction,
      library : SyntaxNode,
      locals : Hash(String, ProjectNativeInstanceReference),
    ) : Nil
      bridge = @inventory.bridge
      tree = bridge.source_origins.root_origin.tree
      root = tree.resolve(tree.root)
      statements = root.children.map { |ref| tree.resolve(ref) }
      start = bridge.hir_snapshot.resolve(instruction.source)
      index = statements.index(&.same?(start))
      unless index && root_source?(instruction.source) && ProjectNativeInstanceForeignRetentionSource.library_matches?(@inventory, library)
        raise ArgumentError.new("foreign retention requires its exact root library and source region")
      end
      source = ProjectNativeInstanceForeignRetentionSource.resolve(tree, statements, index)
      unless source && !source.outside_key_access(tree, statements, index) &&
             locals[source.borrowed_local]? == instruction.borrowed && locals[source.retained_local]? == instruction.retained
        raise ArgumentError.new("foreign retention differs from its exact source operands")
      end
      evidence = {
        {instruction.borrowed_at, source.borrowed_at},
        {instruction.acquired_at, source.acquired_at},
        {instruction.empty_read_at, source.empty_read_at},
        {instruction.retained_at, source.retained_at},
        {instruction.retrieved_at, source.retrieved_at},
        {instruction.released_at, source.released_at},
      }
      unless evidence.all? do |handle, node|
               if handle && node
                 root_source?(handle) && bridge.hir_snapshot.resolve(handle).same?(node)
               else
                 handle.nil? && node.nil?
               end
             end
        raise ArgumentError.new("foreign retention differs from its exact source calls")
      end
      validate_foreign_root_order!(library, statements, index, source.statement_count)
    end

    private def validate_foreign_root_order!(library : SyntaxNode, statements : Array(SyntaxNode), start : Int32, count : Int32) : Nil
      # Cover the complete root stream so a valid-looking operand cannot be
      # obtained by omitting or moving an earlier source assignment.
      actual = [] of NodeRef
      @instructions.each do |instruction|
        case instruction
        when ProjectNativeInstanceConstructInstruction, ProjectNativeInstanceAliasInstruction, ProjectNativeInstancePutsInstruction
          actual << instruction.source.source_ref.node_ref
        when ProjectNativeInstanceJoinedThreadInstruction
          actual << instruction.initialization_source.source_ref.node_ref
          actual << instruction.source.source_ref.node_ref
          actual << instruction.output_binding.source.source_ref.node_ref
        when ProjectNativeInstanceForeignRetentionInstruction
          actual.concat(statements[start, count].map(&.ref))
        end
      end
      expected = statements.reject do |node|
        node.kind.lib_def? || node.kind.class_def? || node.kind.module_def? || node.kind.require?
      end
      unless library.span.end_byte <= expected.first.span.start_byte && actual == expected.map(&.ref)
        raise ArgumentError.new("foreign retention requires the exact root statement order")
      end
    end

    private def reference_owner(
      reference : ProjectNativeInstanceReference,
      objects : Hash(Int32, ProjectNativeInstanceClass),
      results : Hash(Int32, ProjectNativeInstanceInvocation),
    ) : ProjectNativeInstanceTypeKey?
      case reference
      when ProjectNativeInstanceRootRef
        objects[reference.slot]?.try(&.type_key)
      when ProjectNativeInstanceResultRef
        results[reference.value_id]?.try(&.method_ir.method.result_type.nominal_key)
      end
    end

    private def unwrap_source_node(handle : ProjectHirNodeHandle) : SyntaxNode
      node = @inventory.bridge.hir_snapshot.resolve(handle)
      native = @inventory.bridge.source_origins.resolve(@inventory.bridge.to_native(handle))
      current = native.node
      while current.kind.expressions_paren?
        raise ArgumentError.new("parenthesized expression must contain exactly one source child") unless current.children.size == 1
        current = native.origin.tree.resolve(current.children.first)
      end
      current
    end

    private def transparent_ref(tree : SyntaxTree, ref : NodeRef) : NodeRef
      current = tree.resolve(ref)
      while current.kind.expressions_paren?
        raise ArgumentError.new("parenthesized expression must contain exactly one source child") unless current.children.size == 1
        current = tree.resolve(current.children.first)
      end
      current.ref
    end

    private def root_source?(handle : ProjectHirNodeHandle) : Bool
      handle.source_ref.unit_key == @inventory.bridge.source_origins.root_origin.unit_key
    end

    private def constructor_path_matches?(
      origin : ProjectSourceOrigin,
      call : SyntaxNode,
      klass : ProjectNativeInstanceClass,
    ) : Bool
      return false if call.children.empty?
      receiver = origin.tree.resolve(call.children.first)
      return false unless receiver.kind.path? && !receiver.children.empty?
      path = receiver.children.map do |ref|
        segment = origin.tree.resolve(ref)
        return false unless segment.kind.path_segment? && segment.name
        segment.name.not_nil!
      end
      path == klass.type_key.qualified_path
    end

    private def inventory_class_is_exact?(klass : ProjectNativeInstanceClass) : Bool
      selected = @inventory.class_for_path(klass.type_key.qualified_path, klass.type_key.kind)
      selected.try(&.declaration.source_ref) == klass.declaration.source_ref &&
        selected.try(&.type_key.same_type?(klass.type_key)) == true
    end
  end

  abstract class ProjectNativeInstanceProgramBuildResult
  end

  class ProjectNativeInstanceProgramBuilt < ProjectNativeInstanceProgramBuildResult
    getter program : ProjectNativeInstanceProgram

    def initialize(@program : ProjectNativeInstanceProgram)
    end
  end

  class ProjectNativeInstanceProgramRejected < ProjectNativeInstanceProgramBuildResult
    getter code : String
    getter message : String
    getter source : ProjectHirNodeHandle?

    def initialize(@code : String, @message : String, @source : ProjectHirNodeHandle? = nil)
    end
  end

  private class ProjectNativeInstanceProgramRefusal < Exception
    getter code : String
    getter source : ProjectHirNodeHandle?

    def initialize(@code : String, message : String, @source : ProjectHirNodeHandle? = nil)
      super(message)
    end
  end

  class ProjectNativeInstanceProgramBuilder
    def self.build(
      inventory : ProjectNativeInstanceInventory,
      core_bindings : ProjectNativeCoreBindingSet,
      macro_call_admission : ProjectNativeMacroCallAdmission? = nil,
    ) : ProjectNativeInstanceProgramBuildResult
      return ProjectNativeInstanceProgramRejected.new("InvalidProgramInputs", "instance program requires exact inventory and core binding set") unless inventory.class == ProjectNativeInstanceInventory && core_bindings.class == ProjectNativeCoreBindingSet
      ProjectNativeInstanceProgramBuilt.new(ProjectNativeInstanceProgramLowering.new(inventory, core_bindings, macro_call_admission).build)
    rescue ex : ProjectNativeInstanceProgramRefusal
      ProjectNativeInstanceProgramRejected.new(ex.code, ex.message.not_nil!, ex.source)
    rescue ex : ArgumentError | IndexError | OverflowError
      ProjectNativeInstanceProgramRejected.new("InvalidInstanceProgram", ex.message || "source-ordered instance program failed source, call, or type validation")
    end
  end

  private class ProjectNativeInstanceProgramLowering
    def initialize(
      @inventory : ProjectNativeInstanceInventory,
      @core_bindings : ProjectNativeCoreBindingSet,
      @macro_call_admission : ProjectNativeMacroCallAdmission? = nil,
    )
      @instructions = [] of ProjectNativeInstanceProgramInstruction
      @locals = {} of String => Tuple(ProjectNativeInstanceReference, ProjectNativeInstanceTypeKey)
      @next_object_id = 0
      @initializers = [] of Tuple(ProjectNativeInstanceClass, ProjectNativeInstanceInitializerIR)
      @method_irs = {} of ProjectNativeInstanceMethod => ProjectNativeInstanceMethodIR
      @next_value_id = 0
    end

    def build : ProjectNativeInstanceProgram
      origins = @inventory.bridge.source_origins
      require_order = validate_closure_and_get_require_order(origins)
      validate_inventory_declarations!(origins)
      # Lower promises before main so unsupported operations fail at their
      # source even when the method is never called. Reuse these exact IRs.
      contracts = @inventory.no_alloc_methods.map do |method|
        begin
          method_ir_for(method)
        rescue error : ProjectNativeInstanceProgramRefusal
          raise error if error.code == "NoAllocUnproven"
          name = "#{method.owner.qualified_name}##{method.name}"
          raise refusal("NoAllocUnproven", "cannot prove no alloc for #{name}: #{error.message}", error.source || method.declaration)
        end
      end
      root = origins.root_origin
      statements = source_statements(root)
      foreign_library = statements.find(&.kind.lib_def?)
      runtime_seen = false
      thread_seen = false
      foreign_seen = false
      next_statement = 0
      statements.each_with_index do |statement, index|
        next if index < next_statement
        if statement.kind.require?
          raise refusal("LateRequireUnsupported", "root require must precede runtime statements", handle(root, statement.ref)) if runtime_seen
          next
        end
        if statement.kind.module_def? || statement.kind.class_def?
          validate_declaration_tree!(root, statement)
          raise refusal("LateDeclarationUnsupported", "declarations must precede runtime statements", handle(root, statement.ref)) if runtime_seen
          next
        end
        if statement.kind.lib_def?
          unless !runtime_seen && ProjectNativeInstanceForeignRetentionSource.library_matches?(@inventory, statement)
            raise refusal("UnsupportedForeignLibrary", "instance execution requires the exact root ForeignSlot ABI", handle(root, statement.ref))
          end
          next
        end
        runtime_seen = true
        if foreign_library && statement.kind.unless?
          raise refusal("RepeatedForeignRetention", "instance execution admits one foreign-retention region", handle(root, statement.ref)) if foreign_seen
          source = ProjectNativeInstanceForeignRetentionSource.resolve(root.tree, statements, index)
          unless source
            raise refusal("UnsupportedForeignRetention", "expected a private foreign key with the exact borrow, store, read, and delete guards", handle(root, statement.ref))
          end
          if access = source.outside_key_access(root.tree, statements, index)
            location = handle(root, access.node.ref)
            if access.rebinding
              raise refusal("UnsupportedForeignKeyRebinding", "rebinding the private foreign key '#{source.key_local}' is outside the native instance slice", location)
            end
            if access.node.span.start_byte >= source.released_at.span.end_byte
              raise refusal("UseAfterForeignKeyConsumption", "foreign key '#{source.key_local}' was consumed by 'pthread_key_delete'", location)
            end
            raise refusal("UnsupportedForeignRetention", "foreign key '#{source.key_local}' is private to its owning region", location)
          end
          lower_foreign_retention!(root, statement, source)
          foreign_seen = true
          next_statement = index + source.statement_count
          next
        end
        join = statements[index + 1]?
        if join && ProjectNativeInstanceJoinedThreadSource.candidate?(root.tree, join)
          raise refusal("RepeatedJoinedThread", "instance execution admits only one joined thread", handle(root, join.ref)) if thread_seen
          lower_joined_thread!(root, statement, join, statements[index + 2]?)
          thread_seen = true
          next_statement = index + 3
          next
        end
        case
        when statement.kind.assign?
          lower_assignment!(root, statement)
        when statement.kind.call? && statement.name == "puts"
          lower_puts!(root, statement)
        else
          raise refusal("UnsupportedRootOperation", "root execution admits only object bindings and pinned puts", handle(root, statement.ref))
        end
      end
      if foreign_library && !foreign_seen
        raise refusal("MissingForeignRetention", "ForeignSlot requires its source-owned retention region", handle(root, foreign_library.ref))
      end
      reference_methods = @method_irs.values.select { |ir| !ir.reference_tail.nil? }
      ProjectNativeInstanceProgram.issue(@inventory, @core_bindings, @instructions, require_order, reference_methods, contracts)
    end

    private def lower_foreign_retention!(origin : ProjectSourceOrigin, start : SyntaxNode, source : ProjectNativeInstanceForeignRetentionSource) : Nil
      borrowed = @locals[source.borrowed_local]?.try(&.[0])
      retained = @locals[source.retained_local]?.try(&.[0])
      unless borrowed.is_a?(ProjectNativeInstanceRootRef) && retained.is_a?(ProjectNativeInstanceRootRef)
        raise refusal("UnsupportedForeignRetentionOperand", "foreign retention requires aliases of earlier root constructions", handle(origin, start.ref))
      end
      @instructions << ProjectNativeInstanceForeignRetentionInstruction.issue(
        borrowed, retained, handle(origin, source.borrowed_at.ref), handle(origin, source.acquired_at.ref),
        source.empty_read_at.try { |read| handle(origin, read.ref) }, handle(origin, source.retained_at.ref),
        handle(origin, source.retrieved_at.ref), handle(origin, source.released_at.ref), handle(origin, start.ref),
      )
    end

    private def validate_closure_and_get_require_order(origins : ProjectSourceOrigins) : Array(SourceUnitKey)
      origins.origins.each do |origin|
        statements = source_statements(origin)
        edges = origins.require_edges_for(origin)
        require_nodes = statements.select(&.kind.require?)
        unless require_nodes.size == edges.size
          raise refusal("RequireCoverageMismatch", "source require statements differ from sealed require edges", handle(origin, origin.tree.root))
        end
        require_nodes.each do |node|
          matching = edges.select do |edge|
            edge.consumer == origin.unit_key && edge.consumer_revision.same?(origin.revision) &&
              edge.literal == node.value && edge.source_range.start_byte == node.span.start_byte &&
              edge.source_range.end_byte == node.span.end_byte
          end
          unless matching.size == 1 && matching.first.target && matching.first.resolution.resolved?
            raise refusal("UnresolvedRequireEdge", "every require must bind one exact resolved sealed source edge", handle(origin, node.ref))
          end
          unless origins.origin_for(matching.first.target.not_nil!)
            raise refusal("RequireTargetOutsideClosure", "resolved require target is outside the exact sealed closure", handle(origin, node.ref))
          end
        end
      end

      order = [] of SourceUnitKey
      visiting = Set(SourceUnitKey).new
      visited = Set(SourceUnitKey).new
      visit = uninitialized Proc(ProjectSourceOrigin, Nil)
      visit = ->(origin : ProjectSourceOrigin) do
        return if visited.includes?(origin.unit_key)
        if visiting.includes?(origin.unit_key)
          raise refusal("RequireCycleUnsupported", "cyclic source require order is outside the first closed profile", handle(origin, origin.tree.root))
        end
        visiting << origin.unit_key
        source_statements(origin).each do |node|
          next unless node.kind.require?
          edge = origins.require_edges_for(origin).find do |candidate|
            candidate.source_range.start_byte == node.span.start_byte && candidate.source_range.end_byte == node.span.end_byte
          end || raise refusal("RequireEdgeMissing", "source require has no exact sealed edge", handle(origin, node.ref))
          target = edge.target.try { |key| origins.origin_for(key) } ||
                   raise refusal("RequireTargetMissing", "sealed require target has no captured source origin", handle(origin, node.ref))
          visit.call(target)
        end
        visiting.delete(origin.unit_key)
        visited << origin.unit_key
        order << origin.unit_key
        nil
      end
      visit.call(origins.root_origin)
      unless visited.size == origins.origin_count
        raise refusal("UnreachableCapturedSource", "sealed source closure contains a unit unreachable from root require execution", handle(origins.root_origin, origins.root_origin.tree.root))
      end

      origins.origins.each do |origin|
        next if origin.unit_key == origins.root_origin.unit_key
        validate_dependency_declarations!(origin)
      end
      order
    end

    private def validate_dependency_declarations!(origin : ProjectSourceOrigin) : Nil
      source_statements(origin).each do |node|
        next if node.kind.require?
        unless node.kind.module_def? || node.kind.class_def?
          raise refusal("DependencyTopLevelEffectUnsupported", "required source units may contain only require, module, and class declarations", handle(origin, node.ref))
        end
        validate_declaration_tree!(origin, node)
      end
    end

    private def validate_declaration_tree!(origin : ProjectSourceOrigin, node : SyntaxNode) : Nil
      if node.kind.class_def?
        handle(origin, node.ref)
        return
      end
      declaration_ref = ProjectNominalNodeRef.new(origin.unit_key, origin.revision, origin.tree.arena_id, node.ref)
      declaration_event = @inventory.bridge.hir_snapshot.nominal_index.source_declaration_events.find do |event|
        event.source_ref == declaration_ref
      end
      unless node.kind.module_def? && !node.is_abstract && declaration_event &&
             declaration_event.generic_parameter_list_ref.nil? && node.children.size >= 2
        raise refusal("UnsupportedModuleDeclaration", "namespace declarations must be ordinary nongeneric modules", handle(origin, node.ref))
      end
      body = origin.tree.resolve(node.children.last)
      unless body.kind.nominal_body?
        raise refusal("UnsupportedModuleBody", "module body is not the exact nominal body", handle(origin, node.ref))
      end
      body.children.each do |child_ref|
        child = origin.tree.resolve(child_ref)
        unless child.kind.module_def? || child.kind.class_def?
          raise refusal("NamespaceTopLevelEffectUnsupported", "nested namespace bodies may contain only module and class declarations", handle(origin, child.ref))
        end
        validate_declaration_tree!(origin, child)
      end
    end

    private def validate_inventory_declarations!(origins : ProjectSourceOrigins) : Nil
      declarations = [] of ProjectHirNodeHandle
      origins.origins.each do |origin|
        origin.tree.nodes.each do |node|
          declarations << handle(origin, node.ref) if node.kind.class_def?
        end
      end
      declarations.each do |declaration|
        unless @inventory.classes.any? { |klass| klass.declaration.source_ref == declaration.source_ref }
          raise refusal("ClassDeclarationNotSelected", "every source class must have one exact native inventory contribution", declaration)
        end
      end
    end

    private def reference_assignment_call?(tree : SyntaxTree, call : SyntaxNode) : Bool
      return false unless call.kind.call? && call.call_form.try(&.receiver_parenthesized?) == true && call.children.size >= 2
      receiver = unwrap_node(tree, tree.resolve(call.children.first))
      receiver.kind.var? || receiver.kind.call?
    end

    private def lower_assignment!(origin : ProjectSourceOrigin, assignment : SyntaxNode) : Nil
      unless assignment.children.size == 2
        raise refusal("MalformedLocalAssignment", "local assignment requires one target and one value", handle(origin, assignment.ref))
      end
      target = origin.tree.resolve(assignment.children.first)
      unless target.kind.var? && target.name && !target.name.not_nil!.empty?
        raise refusal("UnsupportedLocalTarget", "instance profile assignments require one named local target", handle(origin, target.ref))
      end
      local_name = target.name.not_nil!
      value = origin.tree.resolve(assignment.children.last)
      if value.kind.var?
        binding = @locals[value.name]? if value.name
        raise refusal("AliasOfUnknownLocal", "object alias must name a previously bound object local", handle(origin, value.ref)) unless binding
        @instructions << ProjectNativeInstanceAliasInstruction.issue(local_name, binding[0], handle(origin, assignment.ref))
        @locals[local_name] = binding
        return
      end
      reference_call = unwrap_node(origin.tree, value)
      if reference_assignment_call?(origin.tree, reference_call)
        invocation = lower_receiver_call!(origin, reference_call, ProjectNativeInstanceTypeKind::Reference)
        reference = ProjectNativeInstanceResultRef.new(invocation.result_id)
        @instructions << ProjectNativeInstanceAliasInstruction.issue(local_name, reference, handle(origin, assignment.ref))
        @locals[local_name] = {reference, invocation.method_ir.method.result_type.nominal_key.not_nil!}
        return
      end
      unless ProjectNativeInstanceConstructInstruction.constructor_call?(value)
        raise refusal("UnsupportedConstructorDispatch", "object construction requires a source class .new(...) call", handle(origin, value.ref))
      end
      refuse_if_macro_call!(origin, value)
      receiver = origin.tree.resolve(value.children.first)
      unless receiver.kind.path?
        raise refusal("UnresolvedConstructorOwner", "synthetic new receiver must be one exact qualified class path", handle(origin, receiver.ref))
      end
      path = path_segments(origin, receiver)
      klass = @inventory.class_for_path(path, NominalKind::Class) ||
              raise refusal("UnknownConstructorOwner", "constructor path does not resolve to one exact inventoried class", handle(origin, receiver.ref))
      initializer = initializer_for(klass)
      parameters = initializer.method.parameters
      unless value.children.size == parameters.size + 1
        raise refusal("InvalidConstructorArity", "constructor arguments must match every initializer parameter", handle(origin, value.ref))
      end
      initial_values = [] of Int32 | ProjectNativeInstanceRootRef
      argument_sources = [] of ProjectHirNodeHandle
      parameters.each_with_index do |parameter, index|
        source_node = origin.tree.resolve(value.children[index + 1])
        argument_node = unwrap_node(origin.tree, source_node)
        if expected_owner = parameter.value_type.nominal_key
          binding = @locals[argument_node.name]? if argument_node.kind.var? && argument_node.name
          reference = binding.try(&.[0])
          unless binding && reference.is_a?(ProjectNativeInstanceRootRef) && binding[1].same_type?(expected_owner)
            raise refusal("InvalidConstructorReferenceArgument", "reference initializer argument must name a previously constructed ::#{expected_owner.qualified_name} local", handle(origin, argument_node.ref))
          end
          initial_values << reference
        elsif parameter.value_type.kind.bool?
          initial_values << bool_literal!(origin, argument_node)
        else
          initial_values << int32_literal!(origin, argument_node)
        end
        argument_sources << handle(origin, source_node.ref)
      end
      logical_object_id = @next_object_id
      instruction = ProjectNativeInstanceConstructInstruction.issue(
        logical_object_id,
        local_name,
        klass,
        initializer,
        initial_values,
        argument_sources,
        handle(origin, value.ref),
        handle(origin, assignment.ref),
      )
      @instructions << instruction
      @next_object_id += 1
      @locals[local_name] = {ProjectNativeInstanceRootRef.new(logical_object_id), klass.type_key}
    end

    private def lower_puts!(origin : ProjectSourceOrigin, call : SyntaxNode) : Nil
      refuse_if_macro_call!(origin, call)
      unless call.call_form.try(&.parenthesized_direct?) == true && call.children.size == 1 &&
             !origin.tree.resolve(call.children.first).kind.named_argument? &&
             !origin.tree.resolve(call.children.first).kind.block_argument?
        raise refusal("UnsupportedPutsCallShape", "puts requires one positional parenthesized source expression", handle(origin, call.ref))
      end
      argument = origin.tree.resolve(call.children.first)
      result_id, kind = lower_output_value!(origin, argument)
      binding = root_output_binding!(origin, call, argument, kind)
      @instructions << ProjectNativeInstancePutsInstruction.issue(result_id, binding.argument_source, binding, binding.source)
    end

    # A Bool can only come from an instance call here.
    private def lower_output_value!(origin : ProjectSourceOrigin, argument : SyntaxNode) : Tuple(Int32, ProjectNativeInstanceTypeKind)
      node = unwrap_node(origin.tree, argument)
      unless ProjectNativeInstanceMethodIR.receiver_call?(node)
        return {lower_expression!(origin, node), ProjectNativeInstanceTypeKind::Int32}
      end
      invocation = lower_receiver_call!(origin, node, nil)
      {invocation.result_id, invocation.method_ir.method.result_type.kind}
    end

    private def root_output_binding!(
      origin : ProjectSourceOrigin,
      call : SyntaxNode,
      argument : SyntaxNode,
      argument_kind = ProjectNativeInstanceTypeKind::Int32,
    ) : ProjectNativeRootPutsCallSiteBinding
      puts_handle = handle(origin, call.ref)
      ProjectNativeRootPutsCallSiteResolver.resolve(
        @inventory,
        @core_bindings,
        puts_handle,
        handle(origin, argument.ref),
        argument_kind,
      ) || raise refusal("UnresolvedRootPutsCall", "pinned free puts call-site authority did not resolve", puts_handle)
    end

    private def lower_joined_thread!(origin : ProjectSourceOrigin, initialization : SyntaxNode, join : SyntaxNode, output : SyntaxNode?) : Nil
      source = output.try { |node| ProjectNativeInstanceJoinedThreadSource.resolve(origin.tree, initialization, join, node) }
      unless source && output
        raise refusal("UnsupportedJoinedThread", "joined thread requires a private result local set to 0, a single ::Thread.new block followed by .join, and puts of that local in the pinned Crystal source profile", handle(origin, join.ref))
      end
      if @inventory.bridge.hir_snapshot.nominal_index.root_slot_named("Thread")
        raise refusal("RootThreadReopeningUnsupported", "root Thread source contributions prevent pinned ::Thread selection", handle(origin, source.create.ref))
      end
      # The sealed region binds these two calls to the pinned Thread sources.
      # General macro lookup cannot resolve block applicability on ::Thread.
      refuse_if_macro_call!(origin, output)
      outer = source.invocation
      receiver = origin.tree.resolve(outer.children.first)
      getter_call : ProjectNativeInstanceInvocation? = nil
      if receiver.kind.call?
        unless receiver.call_form.try(&.receiver_parenthesized?) == true && receiver.children.size == 2
          raise refusal("UnsupportedJoinedThreadWorker", "worker admits one direct reference getter", handle(origin, receiver.ref))
        end
        getter_call = resolve_receiver_call!(origin, receiver, ProjectNativeInstanceTypeKind::Reference, 0)
        unless getter_call.direct_reference_getter?
          raise refusal("UnsupportedJoinedThreadWorker", "worker getter must directly read one reference field", getter_call.source)
        end
      end
      invocation = resolve_receiver_call!(origin, outer, ProjectNativeInstanceTypeKind::Int32, getter_call ? 1 : 0, getter_call)
      capture = getter_call || invocation
      roots, results = ProjectNativeInstanceJoinedThreadSource.capture_prefix(@instructions)
      unless ProjectNativeInstanceJoinedThreadSource.capture_compatible?(capture.receiver, capture.method_ir.method.owner, roots, results)
        raise refusal("UnsupportedJoinedThreadWorker", "worker capture requires a main construction or returned allocation, optionally through getters or forwarding", capture.source)
      end
      owner = invocation.method_ir.method.owner
      klass = @inventory.class_for_path(owner.qualified_path, owner.kind).not_nil!
      unless ProjectNativeInstanceJoinedThreadSource.worker_compatible?(invocation, klass)
        raise refusal("UnsupportedJoinedThreadWorker", "joined thread requires a scalar receiver with one Int32 field and a worker method limited to a field read and wrapping Int32 arithmetic", invocation.source)
      end
      binding = root_output_binding!(origin, output, source.output_argument)
      @instructions << ProjectNativeInstanceJoinedThreadInstruction.issue(
        handle(origin, initialization.ref), handle(origin, source.create.ref), invocation, binding, handle(origin, join.ref), getter_call,
      )
    end

    private def lower_expression!(origin : ProjectSourceOrigin, node : SyntaxNode) : Int32
      node = unwrap_node(origin.tree, node)
      if node.kind.number_literal?
        value = int32_literal!(origin, node)
        result_id = @next_value_id
        @next_value_id += 1
        @instructions << ProjectNativeInstanceInt32LiteralInstruction.issue(result_id, value, handle(origin, node.ref))
        return result_id
      end
      if node.kind.call? && node.name == "+" && node.call_form.try(&.operator?) == true && node.children.size == 2
        refuse_if_macro_call!(origin, node)
        left = lower_expression!(origin, origin.tree.resolve(node.children.first))
        right = lower_expression!(origin, origin.tree.resolve(node.children.last))
        binding = @core_bindings.checked_int32_add_for(@inventory) ||
                  raise refusal("CheckedInt32BindingMissing", "pinned checked Int32 addition is not authenticated", handle(origin, node.ref))
        result_id = @next_value_id
        @next_value_id += 1
        @instructions << ProjectNativeInstanceCheckedAddInstruction.issue(result_id, left, right, binding, handle(origin, node.ref))
        return result_id
      end
      if ProjectNativeInstanceMethodIR.receiver_call?(node)
        return lower_receiver_call!(origin, node, ProjectNativeInstanceTypeKind::Int32).result_id
      end
      raise refusal("UnsupportedInt32Expression", "Int32 expressions admit only literals, checked addition, and resolved instance calls", handle(origin, node.ref))
    end

    # Without a result kind, the call can produce either scalar.
    private def lower_receiver_call!(
      origin : ProjectSourceOrigin,
      call : SyntaxNode,
      result_kind : ProjectNativeInstanceTypeKind?,
    ) : ProjectNativeInstanceInvocation
      # Walk only the receiver spine. Resolve each call's arguments after
      # its receiver has a result ID, without a stack for simple local calls.
      chain : Array(SyntaxNode)? = nil
      current = call
      loop do
        receiver = unwrap_node(origin.tree, origin.tree.resolve(current.children.first))
        break unless receiver.kind.call? && receiver.call_form.try(&.receiver_parenthesized?) == true &&
                     receiver.children.size >= 2
        (chain ||= [] of SyntaxNode) << current
        current = receiver
      end
      producer : ProjectNativeInstanceInvocation? = nil
      loop do
        outer = chain.try(&.pop?)
        required = outer ? ProjectNativeInstanceTypeKind::Reference : result_kind
        invocation = resolve_receiver_call!(origin, current, required, receiver_call: producer)
        if outer && !invocation.inline_reference_producer?
          raise refusal("UnsupportedReceiverExpression", "a chained receiver requires a reference getter, a fresh factory, or a method returning self or its reference parameter", handle(origin, current.ref))
        end
        @next_value_id += 1
        @instructions << invocation
        return invocation unless outer
        producer = invocation
        current = outer
      end
    end

    private def resolve_receiver_call!(
      origin : ProjectSourceOrigin,
      call : SyntaxNode,
      result_kind : ProjectNativeInstanceTypeKind?,
      result_id : Int32? = nil,
      receiver_call : ProjectNativeInstanceInvocation? = nil,
    ) : ProjectNativeInstanceInvocation
      refuse_if_macro_call!(origin, call)
      if receiver_call
        receiver_ref = ProjectNativeInstanceResultRef.new(receiver_call.result_id)
        owner = receiver_call.method_ir.method.result_type.nominal_key.not_nil!
      else
        receiver = origin.tree.resolve(call.children.first)
        receiver = unwrap_node(origin.tree, receiver) if result_id.nil?
        unless receiver.kind.var? && receiver.name
          message = result_id ? "receiver call must use a local object binding" : "receiver call must use a local object binding or a chain starting at one"
          raise refusal("UnsupportedReceiverExpression", message, handle(origin, receiver.ref))
        end
        receiver_ref, owner = @locals[receiver.name.not_nil!]? ||
                              raise refusal("UnboundReceiverLocal", "receiver local does not name a previously bound object", handle(origin, receiver.ref))
      end
      name = call.name || raise refusal("UnnamedInstanceCall", "receiver call has no method name", handle(origin, call.ref))
      method = @inventory.resolve_method(owner, name, call.children.size - 1) ||
               raise refusal("UnresolvedInstanceMethod", "receiver name and arity do not resolve on the exact object's class", handle(origin, call.ref))
      method_ir = method_ir_for(method)
      unless result_kind ? method.result_type.kind == result_kind : method.result_type.scalar?
        expected = result_kind ? (result_kind.int32? ? "Int32" : "a reference") : "Int32 or Bool"
        raise refusal("InvalidInstanceCallResult", "instance call must produce #{expected} here", handle(origin, call.ref))
      end
      parameters = method.parameters
      # Workers supply their own IDs. Main assigns the call's ID only after
      # every computed argument has emitted its own instructions, left to right.
      computed = result_id.nil? && method_ir.accepts_computed_arguments?
      if parameter = parameters.first?
        argument_node = origin.tree.resolve(call.children[1])
        argument_value = instance_argument!(origin, argument_node, parameter.value_type, computed)
      end
      if parameters.size > 1 && (method_ir.allocation || method_ir.int32_body?)
        additional = Array(ProjectNativeInstanceArgument).new(parameters.size - 1) do |offset|
          node = origin.tree.resolve(call.children[offset + 2])
          value = instance_argument!(origin, node, parameters[offset + 1].value_type, computed)
          ProjectNativeInstanceArgument.new(value, handle(origin, node.ref))
        end
      end
      counter = if method_ir.reference_tail
                  counter_source = origin.tree.resolve(call.children[2])
                  counter_handle = handle(origin, counter_source.ref)
                  value = ProjectNativeInstanceReferenceTailSource.literal(unwrap_node(origin.tree, counter_source)) ||
                          raise refusal("NonInt32Literal", "reference-tail call counter must be a decimal Int32 literal", counter_handle)
                  ProjectNativeInstanceCounterArgument.new(value, counter_handle)
                end
      ProjectNativeInstanceInvocation.issue(
        result_id || @next_value_id,
        receiver_ref,
        method_ir,
        argument_value,
        argument_node.try { |node| handle(origin, node.ref) },
        handle(origin, call.ref),
        counter,
        additional,
      )
    end

    private def instance_argument!(origin : ProjectSourceOrigin, node : SyntaxNode,
                                   type : ProjectNativeInstanceValueType, computed : Bool = false) : ProjectNativeInstanceOperand
      operand = unwrap_node(origin.tree, node)
      if computed && type.kind.int32? && !operand.kind.number_literal?
        if operand.kind.var?
          raise refusal("UnsupportedInt32Expression", "factory Int32 arguments require unsuffixed decimal Int32 literals or supported Int32 expressions", handle(origin, operand.ref))
        end
        return ProjectNativeInstanceScalarRef.new(lower_expression!(origin, node))
      end
      return int32_literal!(origin, operand) if type.kind.int32?
      return bool_literal!(origin, operand) if type.kind.bool?
      expected_owner = type.nominal_key.not_nil!
      if computed && operand.kind.call? && operand.call_form.try(&.receiver_parenthesized?) == true && operand.children.size >= 2
        invocation = lower_receiver_call!(origin, operand, ProjectNativeInstanceTypeKind::Reference)
        unless invocation.inline_reference_producer?
          raise refusal("UnsupportedFactoryReferenceArgument", "reference arguments require a reference getter, a fresh factory, or a method returning self or its reference parameter", handle(origin, operand.ref))
        end
        unless invocation.method_ir.method.result_type.same_type?(type)
          raise refusal("InvalidInstanceReferenceArgument", "reference argument must produce ::#{expected_owner.qualified_name}", handle(origin, operand.ref))
        end
        return ProjectNativeInstanceResultRef.new(invocation.result_id)
      end
      binding = @locals[operand.name]? if operand.kind.var? && operand.name
      unless binding && binding[1].same_type?(expected_owner)
        raise refusal("InvalidInstanceReferenceArgument", "reference argument must name an object of ::#{expected_owner.qualified_name}", handle(origin, operand.ref))
      end
      binding[0]
    end

    private def refuse_if_macro_call!(origin : ProjectSourceOrigin, call : SyntaxNode) : Nil
      admission = @macro_call_admission || return
      refusal_message = admission.refusal_for_revision_call(origin.revision, origin.tree, call)
      if refusal_message
        raise refusal("MacroAdmissionRefused", refusal_message.not_nil!, handle(origin, call.ref))
      end
    rescue ArgumentError | IndexError
      raise refusal("MacroAdmissionIncomplete", "macro lookup could not authenticate this exact instance call", handle(origin, call.ref))
    end

    private def initializer_for(klass : ProjectNativeInstanceClass) : ProjectNativeInstanceInitializerIR
      cached = @initializers.find { |entry| entry[0].type_key.same_type?(klass.type_key) }
      return cached.not_nil![1] if cached
      result = ProjectNativeInstanceInitializerLowerer.lower(@inventory, klass)
      ir = case result
           when ProjectNativeInstanceInitializerBuilt
             result.ir
           when ProjectNativeInstanceInitializerRejected
             raise refusal("InitializerRejected:#{result.code}", result.message, result.source)
           else
             raise refusal("InitializerRejected", "initializer lowering returned an unsupported result")
           end
      unless ProjectNativeInstanceConstructInstruction.supported_initializer?(klass, ir)
        raise refusal("UnsupportedInstanceClassProfile", "class must initialize every field once using Int32 or Bool parameters, strong references from parameters and self, or zero-filled Int32 arrays")
      end
      if ir.field_writes.any?(&.zero_fill?) && !@core_bindings.int32_array_source_for?(@inventory)
        raise refusal("UnsupportedArraySource", "array fields need the pinned Crystal StaticArray source")
      end
      @initializers << {klass, ir}
      ir
    end

    private def method_ir_for(method : ProjectNativeInstanceMethod) : ProjectNativeInstanceMethodIR
      pending = method
      until @method_irs.has_key?(pending)
        ir = lower_method_ir!(pending)
        @method_irs[pending] = ir
        call = ir.reference_tail.try(&.call)
        break unless call
        pending = call.target
      end
      @method_irs[method]
    end

    private def lower_method_ir!(method : ProjectNativeInstanceMethod) : ProjectNativeInstanceMethodIR
      result = ProjectNativeInstanceMethodLowerer.lower(@inventory, method, @core_bindings, @macro_call_admission)
      case result
      when ProjectNativeInstanceIRBuilt
        result.ir
      when ProjectNativeInstanceIRRejected
        if method.no_alloc?
          path = ([method] + result.call_path).join(" -> ") { |entry| "#{entry.owner.qualified_name}##{entry.name}" }
          raise refusal("NoAllocUnproven", "cannot prove no alloc for #{path}: #{result.message}", result.source || method.declaration)
        end
        raise refusal("MethodRejected:#{result.code}", result.message, result.source)
      else
        raise refusal("MethodRejected", "instance method lowering returned an unsupported result")
      end
    end

    private def source_statements(origin : ProjectSourceOrigin) : Array(SyntaxNode)
      root = origin.tree.resolve(origin.tree.root)
      refs = root.kind.expressions? ? root.children : [root.ref]
      refs.map { |ref| origin.tree.resolve(ref) }
    end

    private def path_segments(origin : ProjectSourceOrigin, path : SyntaxNode) : Array(String)
      raise refusal("InvalidTypePath", "class receiver path has no segments", handle(origin, path.ref)) if path.children.empty?
      path.children.map do |ref|
        segment = origin.tree.resolve(ref)
        unless segment.kind.path_segment? && segment.name
          raise refusal("InvalidTypePath", "class receiver path contains a non-segment", handle(origin, ref))
        end
        segment.name.not_nil!
      end
    end

    private def bool_literal!(origin : ProjectSourceOrigin, node : SyntaxNode) : Int32
      ProjectNativeInt32BodySource.bool_literal(node) ||
        raise refusal("NonBoolLiteral", "a Bool argument of a call in the main program is true or false", handle(origin, node.ref))
    end

    private def int32_literal!(origin : ProjectSourceOrigin, node : SyntaxNode) : Int32
      payload = node.integer_literal
      unless node.kind.number_literal? && payload && payload.kind.decimal? && !payload.raw_spelling.ends_with?("_i64")
        raise refusal("NonInt32Literal", "first instance program profile admits unsuffixed decimal Int32 literals", handle(origin, node.ref))
      end
      node.value.try(&.to_i32?) || raise refusal("NonInt32Literal", "literal does not fit the signed Int32 source ABI", handle(origin, node.ref))
    end

    private def unwrap_node(tree : SyntaxTree, node : SyntaxNode) : SyntaxNode
      current = node
      while current.kind.expressions_paren?
        raise refusal("MalformedParenthesizedExpression", "parentheses must contain one exact expression", handle_tree_node(tree, current.ref)) unless current.children.size == 1
        current = tree.resolve(current.children.first)
      end
      current
    end

    private def handle_tree_node(tree : SyntaxTree, ref : NodeRef) : ProjectHirNodeHandle
      origin = @inventory.bridge.source_origins.origins.find { |candidate| candidate.tree.same?(tree) } ||
               raise ArgumentError.new("syntax tree is outside the sealed source closure")
      handle(origin, ref)
    end

    private def handle(origin : ProjectSourceOrigin, ref : NodeRef) : ProjectHirNodeHandle
      @inventory.bridge.to_hir(origin.ref(ref))
    end

    private def refusal(code : String, message : String, source : ProjectHirNodeHandle? = nil) : ProjectNativeInstanceProgramRefusal
      ProjectNativeInstanceProgramRefusal.new(code, message, source)
    end
  end
end
