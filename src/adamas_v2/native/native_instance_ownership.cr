require "set"
require "./project_native_instance_emission_plan"
require "./project_native_instance_placement_analysis"

module AdamasV2
  # A single lifetime for every construction in main. This certificate has
  # no drop schedule and cannot authorize individual releases on a cycle.
  class NativeInstanceMainFrame
    alias FactorySites = NamedTuple(bytes: UInt64, count: Int32)

    getter bytes : UInt64
    getter method_frame_bytes : UInt64

    protected def initialize(
      @objects : Array(Tuple(Int32, UInt64)),
      @bytes : UInt64,
      @method_frame_bytes : UInt64,
      @factory_results : Hash(Int32, FactorySites),
    )
    end

    def each_object(& : Int32, UInt64 ->) : Nil
      @objects.each { |id, bytes| yield id, bytes }
    end

    def each_factory_site(& : Int32, Int32, UInt64 ->) : Nil
      @factory_results.each do |result_id, sites|
        sites[:count].times { |index| yield result_id, index, sites[:bytes] }
      end
    end

    def factory_site_count(result_id : Int32) : Int32
      @factory_results[result_id]?.try(&.[:count]) || 0
    end

    def factory_result?(result_id : Int32) : Bool
      @factory_results.has_key?(result_id)
    end

    def factory_results? : Bool
      !@factory_results.empty?
    end
  end

  # A closed, straight-line ownership proof for the hybrid runtime profile.
  # The proof permits owned storage without a GC allocation. One owner remains
  # live through the last use, including the complete joined-thread region.
  class NativeInstanceOwnership
    # Limit object storage, including alignment padding, independently of
    # LLVM's choice of spills and other frame contents.
    private MAIN_STACK_LIMIT = 4096_u64
    private alias MethodCatalog = Hash(ProjectNativeInstanceMethod, ProjectNativeInstanceMethodIR)
    # An exact single-site factory maps fields to initializer SSA IDs.
    # A graph factory certifies the caller region without claiming an exact edge.
    private alias FactorySources = Hash(ProjectNativeInstanceMethod, Hash(Int32, Int32)?)

    @atomic : Set(Int32)
    @drops : Array(Array(Tuple(Int32, Int32))?)
    @roots : Set(Int32)
    @origins : Hash(Int32, Int32)
    @children : Hash(Int32, Hash(Int32, Int32))

    private def initialize(
      @atomic : Set(Int32),
      @drops : Array(Array(Tuple(Int32, Int32))?),
      @roots : Set(Int32),
      @origins : Hash(Int32, Int32),
      @children : Hash(Int32, Hash(Int32, Int32)),
    )
    end

    # The counted proof never accepts a lifetime that requires frame storage.
    def self.build(plan : ProjectNativeInstanceEmissionPlan) : NativeInstanceOwnership?
      for_emission(plan, elide: false).as(NativeInstanceOwnership?)
    end

    # Only a freshly validated, exact emission plan can issue either proof.
    # Any unsupported instruction rejects the whole proof and keeps the GC path.
    def self.for_emission(plan : ProjectNativeInstanceEmissionPlan, *, elide : Bool) : NativeInstanceOwnership | NativeInstanceMainFrame | Nil
      unless plan.class == ProjectNativeInstanceEmissionPlan
        raise ProjectNativeInstanceEmissionPlanError.new("InvalidPlan", "ownership requires an exact emission plan")
      end
      plan.validate!
      return unless plan.runtime_facts.permits_local_arc?
      return if ProjectNativeInstancePlacementAnalysis.implicit_observer(plan)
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
        return if fields.empty? || !fields.all? { |field| field.value_type.kind.int32? || field.value_type.kind.reference? } ||
                  alignment == 0 || 8_u32 % alignment != 0 || layout.size_bytes == 0 || layout.size_bytes > UInt64::MAX - 8_u64
        classes[entry.klass.type_key] = entry
        fields_by_class[entry.klass.type_key] = fields
      end

      instructions = plan.program.instructions
      # The program seals one emitted IR per exact source declaration.
      # A local call and a main call can lower the same leaf separately.
      methods = plan.method_irs.to_h { |ir| {ir.method, ir} }
      frame_allowed = elide && plan.runtime_facts.permits_main_stack? && !plan.program.foreign_retention
      method_frame_bytes = 0_u64
      factory_methods = FactorySources.new
      if methods.each_value.any? { |ir| ir.allocation_count > 0 }
        return unless frame_allowed && !plan.program.joined_thread
        methods.each_value do |ir|
          next if ir.allocation_count == 0
          entry = classes[ir.method.owner]?
          return unless entry
          if sources = factory_sources(ir, entry)
            factory_methods[ir.method] = sources
            next
          end
          if ir.method.result_type.kind.reference?
            return unless (ir.allocation_count > 1 || ir.return_choice) && !ir.reference_tail &&
                          ir.method.result_type.same_type?(ProjectNativeInstanceValueType.reference(ir.method.owner)) &&
                          ir.method.parameters.all? { |p| !p.instance_variable && (p.value_type.kind.int32? || p.value_type.kind.reference?) } &&
                          allocating_method_bytes(ir, entry, methods, caller_owned: true)
            factory_methods[ir.method] = nil
            next
          end
          # A method-local allocation cannot borrow a caller field. Keep
          # its links closed over the method frame, including every branch.
          link = ProjectNativeInstanceValueType.reference(ir.method.owner)
          return unless entry.klass.fields.all? { |field| field.value_type.kind.int32? || field.value_type.same_type?(link) }
          parameters = ir.method.parameters
          return unless !ir.reference_tail && ir.method.result_type.kind.int32? &&
                        parameters.size == 1 && parameters.first.value_type.kind.int32? &&
                        !parameters.first.instance_variable
          bytes = allocating_method_bytes(ir, entry, methods)
          return unless bytes
          method_frame_bytes = Math.max(method_frame_bytes, bytes)
        end
      end
      # Decide capacity before admitting any frame-only operation. Never
      # downgrade a partially proved cycle to the heap drop schedule.
      frame = main_frame(instructions, classes, method_frame_bytes, factory_methods) if frame_allowed
      return if (method_frame_bytes > 0 || !factory_methods.empty?) && !frame
      # A write through a selected result can affect any earlier alias. In
      # this frame-only proof all edges stay within main. Use typed witnesses
      # for the whole program and never consult an obsolete exact edge.
      region_only = factory_methods.has_value?(nil)
      roots = {} of Int32 => ProjectNativeInstanceClass
      construction_order = [] of Int32
      children = {} of Int32 => Hash(Int32, Int32)
      origins = {} of Int32 => Int32
      last_use = {} of Int32 => Int32
      aliases = Hash(Int32, Int32).new(0)
      atomic = Set(Int32).new
      scalars = Set(Int32).new
      values = Set(Int32).new
      # The emitter emits the complete method catalog, including methods not
      # reached by the main instruction stream. None may escape this profile.
      methods.each_value do |ir|
        next if ir.allocation_count > 0 # Already checked against the combined frame limit.
        entry = classes[ir.method.owner]?
        fields = fields_by_class[ir.method.owner]?
        return unless entry && fields
        if ir.method.result_type.kind.int32? && ir.method.parameters.size == 1
          parameter = ir.method.parameters.first
          return unless parameter.value_type.kind.int32? && !parameter.instance_variable &&
                        scalar_leaf?(ir, entry.klass, fields)
        else
          return unless getter_leaf?(ir, entry.klass, fields) ||
                        (method_frame_bytes == 0 && forwarding_leaf?(ir)) ||
                        (frame && reference_store(ir, fields))
        end
      end

      instructions.each_with_index do |instruction, index|
        case instruction
        when ProjectNativeInstanceConstructInstruction
          id = instruction.logical_object_id
          entry = classes[instruction.klass.type_key]?
          return unless entry && entry.klass.same?(instruction.klass) && !roots.has_key?(id)
          initializer = instruction.initializer
          return unless initializer.klass.same?(instruction.klass) &&
                        ProjectNativeInstanceConstructInstruction.supported_initializer?(instruction.klass, initializer)
          arguments = instruction.initial_values
          formals = initializer.formals
          return unless formals.size == arguments.size + 1
          field_links = nil.as(Hash(Int32, Int32)?)
          initializer.field_writes.each do |write|
            field = write.field
            return unless write.receiver_id == 0 && write.value_id >= 0 &&
                          (formal = formals[write.value_id]?) && formal.value_id == write.value_id &&
                          formal.value_type.same_type?(field.value_type)
            if write.value_id == 0
              return unless frame && field.value_type.kind.reference?
              (field_links ||= {} of Int32 => Int32)[field.index] = id
              next
            end
            argument = arguments[write.value_id - 1]?
            if field.value_type.kind.int32?
              return unless argument.is_a?(Int32)
            elsif field.value_type.kind.reference?
              return unless argument.is_a?(ProjectNativeInstanceRootRef) && (child = roots[argument.slot]?) &&
                            field.value_type.same_type?(ProjectNativeInstanceValueType.reference(child.type_key))
              (field_links ||= {} of Int32 => Int32)[field.index] = argument.slot
            else
              return
            end
          end
          children[id] = field_links if field_links
          roots[id] = instruction.klass
          construction_order << id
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
          ir = instruction.method_ir
          if frame && factory_methods.has_key?(ir.method)
            return unless ir.same?(methods[ir.method]?) && ir.method.owner.same_type?(klass.type_key)
            # Root IDs and invocation result IDs are separate nonnegative
            # namespaces. Only this frame-local origin map uses negative IDs.
            origin = -1 - instruction.result_id
            # Check every operand before publishing the result. A getter
            # argument borrows its earlier snapshot even after a relink.
            return if roots.has_key?(origin)
            bindings = factory_bindings(instruction, ir, plan, roots, origins, scalars)
            return unless bindings
            if !region_only && (sources = factory_methods[ir.method]) && !sources.empty?
              bindings[instruction.argument_count + 1] = origin
              links = {} of Int32 => Int32
              sources.each do |field, source|
                target = bindings[source]?
                return unless target
                links[field] = target
              end
              children[origin] = links
            end
            roots[origin] = klass
            origins[instruction.result_id] = origin
          elsif frame && ir.reference_tail
            arg = instruction.argument.as?(ProjectNativeInstanceReference)
            arg_id = arg && resolve(arg, roots, origins)
            return unless arg_id && instruction.class == ProjectNativeInstanceInvocation &&
                          (setter = catalog_target(ir, methods)) && ir.method.owner.same_type?(klass.type_key) &&
                          instruction.argument_count == 1 && instruction.counter &&
                          plan.invocation_root_slot(instruction.result_id).nil? &&
                          (store = reference_store(setter, fields_by_class[klass.type_key])) &&
                          store.field.same?(ir.reference_tail.try(&.store).try(&.field)) &&
                          store.field.value_type.same_type?(ProjectNativeInstanceValueType.reference(roots[arg_id].type_key)) &&
                          scalars.add?(instruction.result_id)
            unless region_only
              return unless (links = children[id]?) && links.has_key?(store.field.index)
              # Older getter SSA results keep the object they observed.
              links[store.field.index] = arg_id
            end
          elsif formal = ir.forwarded_reference_formal
            arg = instruction.argument.as?(ProjectNativeInstanceReference)
            arg_id = arg && resolve(arg, roots, origins)
            return unless arg_id && forwarding_call?(instruction, klass, roots[arg_id], methods, plan)
            # Both operands remain live through evaluation of the call. A
            # borrowed SSA result acquires no additional ownership.
            last_use[id] = index
            last_use[arg_id] = index
            origins[instruction.result_id] = formal.value_id == 0 ? id : arg_id
          elsif instruction.method_ir.reference_getter_read
            return unless plan.invocation_root_slot(instruction.result_id).nil? &&
                          (field = getter_field(instruction, klass, methods))
            if region_only
              return unless (key = field.value_type.nominal_key) && (entry = classes[key]?)
              child = -1 - instruction.result_id
              return if roots.has_key?(child)
              roots[child] = entry.klass
            else
              return unless (child = children[id]?.try(&.[field.index]?))
              last_use[id] = index
              last_use[child] = index
            end
            origins[instruction.result_id] = child
          else
            return unless scalar_call?(instruction, klass, methods, scalars) &&
                          scalars.add?(instruction.result_id)
            last_use[id] = index
          end
        when ProjectNativeInstanceJoinedThreadInstruction
          # Resolve only the captured pointer in main. The worker's getter
          # result lives in a separate SSA namespace and borrows its field.
          id = resolve(instruction.capture.receiver, roots, origins)
          return unless id && (owner = roots[id]?)
          if getter = instruction.getter_call
            return unless field = getter_field(getter, owner, methods)
            child = children[id]?.try(&.[field.index]?)
            return unless child && (owner = roots[child]?)
          end
          call = instruction.invocation
          return unless call.argument.is_a?(Int32) && scalar_call?(call, owner, methods, scalars)
          # The sealed instruction blocks main until join and permits only
          # a read-only leaf, optionally through one getter. Every frame
          # object remains live. Either pthread failure exits without returning.
          next if frame
          # On the heap, only the capture acquires a worker owner. The
          # reverse walk keeps all immutable reference edges live through join.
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

      return frame if frame

      # Heap edges point strictly backwards in construction order. One reverse
      # pass extends every child through every parent's last use, including
      # transitive parents. The same order destroys parents before children.
      drops = Array(Array(Tuple(Int32, Int32))?).new(instructions.size, nil)
      construction_order.reverse_each do |id|
        index = last_use[id]
        children[id]?.try &.each_value do |child|
          last_use[child] = Math.max(last_use[child], index)
        end
        (drops[index] ||= [] of Tuple(Int32, Int32)) << {id, aliases[id]}
      end
      new(atomic, drops, roots.keys.to_set, origins, children)
    end

    private def self.main_frame(
      instructions : Array(ProjectNativeInstanceProgramInstruction),
      classes : Hash(ProjectNativeInstanceTypeKey, ProjectNativeInstancePlannedClass),
      method_frame_bytes : UInt64,
      factory_methods : FactorySources,
    ) : NativeInstanceMainFrame?
      objects = [] of Tuple(Int32, UInt64)
      factory_results = {} of Int32 => NativeInstanceMainFrame::FactorySites
      total = 0_u64
      instructions.each do |instruction|
        count = 1
        case instruction
        when ProjectNativeInstanceConstructInstruction
          entry = classes[instruction.klass.type_key]?
          return unless entry
          bytes = entry.layout.size_bytes
          objects << {instruction.logical_object_id, bytes}
        when ProjectNativeInstanceInvocation
          method = instruction.method_ir.method
          next unless factory_methods.has_key?(method)
          entry = classes[method.owner]?
          id = instruction.result_id
          return unless entry && id >= 0 && !factory_results.has_key?(id)
          bytes = entry.layout.size_bytes
          count = instruction.method_ir.allocation_count
          return unless count > 0
          factory_results[id] = {bytes: bytes, count: count}
        else
          next
        end
        # Layout validation bounds the rounding. Check before multiplying,
        # charging all sites even when a runtime choice returns only one.
        stride = (bytes + 7_u64) & ~7_u64
        return if count.to_u64 > (MAIN_STACK_LIMIT - method_frame_bytes - total) // stride
        total += stride * count.to_u64
      end
      return if objects.empty? || (!factory_methods.empty? && factory_results.empty?)
      NativeInstanceMainFrame.new(objects, total, method_frame_bytes, factory_results)
    end

    # A private method-local graph has one Int32 formal.
    # A self initializer names the fresh object, never the method receiver.
    private def self.fresh_initializer?(op : ProjectNativeInstanceIROperation, field : ProjectNativeInstanceField, receiver : Int32) : Bool
      if field.value_type.kind.int32?
        op.initializer_literal.nil? ? op.left_id == 1 : op.left_id.nil?
      else
        op.initializer_literal.nil? && op.left_id == receiver &&
          field.value_type.same_type?(ProjectNativeInstanceValueType.reference(field.owner))
      end
    end

    # The sealed IR assigns explicit formals 1..N and the single fresh
    # allocation N+1. An initialized edge can name only one of these.
    private def self.factory_sources(ir : ProjectNativeInstanceMethodIR, entry : ProjectNativeInstancePlannedClass) : Hash(Int32, Int32)?
      method = ir.method
      fields = entry.klass.fields
      return unless ir.allocation_count == 1 && !ir.reference_tail &&
                    method.result_type.same_type?(ProjectNativeInstanceValueType.reference(method.owner))
      formals = ir.formals
      return unless formals.size > 1
      method.parameters.each do |parameter|
        return if parameter.instance_variable || !(parameter.value_type.kind.int32? || parameter.value_type.kind.reference?)
      end
      allocation = ir.allocation
      returned = ir.returned_allocation
      operations = ir.operations
      return unless allocation && returned.try(&.same?(allocation)) && ir.returned_allocation_index == 0 &&
                    operations.size == fields.size + 2 && operations.first.same?(allocation)
      allocation_id = allocation.result_id
      return unless allocation_id == formals.size
      terminal = operations.last
      return unless terminal.kind.return_value? && terminal.left_id == allocation_id && terminal.return_choice.nil?
      seen = Set(Int32).new
      sources = {} of Int32 => Int32
      operations[1...-1].each do |operation|
        field = operation.field
        return unless field && operation.kind.initialize_field? && operation.receiver_id == allocation_id &&
                      field.owner.same_type?(method.owner) && fields[field.index]?.try(&.same?(field)) && seen.add?(field.index)
        source = operation.left_id
        if operation.initializer_literal
          return unless field.value_type.kind.int32? && source.nil?
          next
        end
        return unless source && source > 0
        if source == allocation_id
          return unless field.value_type.same_type?(method.result_type)
        else
          return unless (formal = formals[source]?) && formal.value_id == source && formal.value_type.same_type?(field.value_type)
        end
        sources[field.index] = source if field.value_type.kind.reference?
      end
      sources if seen.size == fields.size
    end

    private def self.factory_bindings(
      invocation : ProjectNativeInstanceInvocation,
      ir : ProjectNativeInstanceMethodIR,
      plan : ProjectNativeInstanceEmissionPlan,
      roots : Hash(Int32, ProjectNativeInstanceClass),
      origins : Hash(Int32, Int32),
      scalars : Set(Int32),
    ) : Hash(Int32, Int32)?
      formals = ir.formals
      return unless invocation.class == ProjectNativeInstanceInvocation && ir.inventory.same?(plan.program.inventory) &&
                    invocation.argument_count == formals.size - 1 && invocation.counter.nil? &&
                    (base = plan.invocation_root_slot(invocation.result_id))
      result_slot = plan.invocation_result_root_slot(invocation.result_id)
      if ir.return_choice
        return unless result_slot.nil?
      else
        return unless (index = ir.returned_allocation_index) && result_slot == base + index
      end
      bindings = {} of Int32 => Int32
      invocation.argument_count.times do |index|
        formal = formals[index + 1]
        return unless formal.value_id == index + 1
        argument = invocation.argument_at(index)
        case argument
        when Int32
          return unless formal.value_type.kind.int32?
        when ProjectNativeInstanceScalarRef
          return unless formal.value_type.kind.int32? && scalars.includes?(argument.value_id)
        when ProjectNativeInstanceReference
          id = resolve(argument, roots, origins)
          return unless id && (klass = roots[id]?) &&
                        formal.value_type.same_type?(ProjectNativeInstanceValueType.reference(klass.type_key))
          bindings[formal.value_id] = id
        else
          return
        end
      end
      bindings
    end

    # A non-recursive tail stores its reference formal and returns a literal.
    # The child may have a different nominal type from its holder.
    private def self.reference_store(
      ir : ProjectNativeInstanceMethodIR,
      fields : Array(ProjectNativeInstanceField),
    ) : ProjectNativeInstanceReferenceStore?
      tail = ir.reference_tail
      return unless tail && !tail.call && ir.operations.empty? && (store = tail.store)
      method = ir.method
      parameters = method.parameters
      field = store.field
      return unless method.result_type.kind.int32? && parameters.size == 2 &&
                    parameters.none?(&.instance_variable) && parameters[1].value_type.kind.int32? &&
                    field.owner.same_type?(method.owner) && fields[field.index]?.try(&.same?(field)) &&
                    field.value_type.kind.reference? && field.value_type.same_type?(parameters[0].value_type)
      store
    end

    # True for the exact construction whose address is published to the
    # joined worker. All other proven constructions have local ARC scope.
    def atomic?(logical_id : Int32) : Bool
      @atomic.includes?(logical_id)
    end

    # Yield the construction ID and its acquired local alias count after the
    # instruction completes. No mutable schedule storage escapes this object.
    def each_drop(index : Int32, & : Int32, Int32 ->) : Nil
      return unless index >= 0 && (drops = @drops[index]?)
      drops.each { |drop| yield drop[0], drop[1] }
    end

    # Each strong field owns one reference, including repeated targets.
    def each_child(logical_id : Int32, & : Int32 ->) : Nil
      @children[logical_id]?.try &.each_value { |child| yield child }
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

    private def self.getter_leaf?(
      ir : ProjectNativeInstanceMethodIR,
      klass : ProjectNativeInstanceClass,
      fields : Array(ProjectNativeInstanceField),
    ) : Bool
      return false if ir.allocation_count != 0 || ir.reference_tail
      method = ir.method
      return false unless method.result_type.kind.reference? && method.parameters.size == 1 &&
                          !method.parameters.first.instance_variable && method.parameters.first.value_type.kind.int32?
      read = ir.reference_getter_read
      return false unless read && (field = read.field) && field.value_type.kind.reference? &&
                          field.owner.same_type?(klass.type_key) && fields[field.index]?.try(&.same?(field))
      returned = ir.operations.last
      returned.return_choice.nil? && returned.left_id == read.result_id
    end

    # A factory and main can lower the same accessor separately. Check the
    # exact declaration and inventory, then use the body emitted for both.
    private def self.catalog_target(ir : ProjectNativeInstanceMethodIR, methods : MethodCatalog) : ProjectNativeInstanceMethodIR?
      target = methods[ir.method]?
      return unless ir.class == ProjectNativeInstanceMethodIR && target &&
                    target.inventory.same?(ir.inventory) && target.method.same?(ir.method)
      target
    end

    private def self.getter_field(
      call : ProjectNativeInstanceInvocation,
      klass : ProjectNativeInstanceClass,
      methods : MethodCatalog,
    ) : ProjectNativeInstanceField?
      ir = call.method_ir
      return unless call.direct_reference_getter? && call.argument_count == 1 &&
                    (target = catalog_target(ir, methods)) && ir.method.owner.same_type?(klass.type_key) &&
                    (field = target.reference_getter_read.try(&.field))
      field if field.same?(ir.reference_getter_read.try(&.field))
    end

    private def self.forwarding_call?(
      call : ProjectNativeInstanceInvocation,
      klass : ProjectNativeInstanceClass,
      argument_class : ProjectNativeInstanceClass,
      methods : MethodCatalog,
      plan : ProjectNativeInstanceEmissionPlan,
    ) : Bool
      ir = call.method_ir
      call.class == ProjectNativeInstanceInvocation && ir.class == ProjectNativeInstanceMethodIR &&
        ir.same?(methods[ir.method]?) && ir.method.owner.same_type?(klass.type_key) &&
        ir.method.owner.same_type?(argument_class.type_key) && forwarding_leaf?(ir) &&
        call.counter.nil? && call.argument_count == 1 && plan.invocation_root_slot(call.result_id).nil?
    end

    private def self.scalar_call?(
      call : ProjectNativeInstanceInvocation,
      klass : ProjectNativeInstanceClass,
      methods : MethodCatalog,
      scalars : Set(Int32),
    ) : Bool
      ir = call.method_ir
      method = ir.method
      return false unless call.class == ProjectNativeInstanceInvocation &&
                          ir.class == ProjectNativeInstanceMethodIR &&
                          methods[method]?.try(&.inventory.same?(ir.inventory)) &&
                          method.owner.same_type?(klass.type_key) && method.result_type.kind.int32? &&
                          method.parameters.size == 1 && method.parameters.first.value_type.kind.int32? &&
                          call.counter.nil? && call.argument_count == 1
      arg = call.argument
      return false unless arg.is_a?(Int32) ||
                          (arg.is_a?(ProjectNativeInstanceScalarRef) && scalars.includes?(arg.value_id))
      true
    end

    # Private graphs start at self. Caller-owned graphs may also borrow
    # typed formals from main. The sealed plan validates every initializer,
    # reference choice and call. No callee here can allocate or publish.
    private def self.allocating_method_bytes(
      ir : ProjectNativeInstanceMethodIR,
      entry : ProjectNativeInstancePlannedClass,
      methods : MethodCatalog,
      *,
      caller_owned : Bool = false,
    ) : UInt64?
      return unless ir.allocation
      formals = ir.formals if caller_owned
      total = 0_u64
      fresh = Set(Int32).new
      owner = entry.klass.type_key
      ir.operations.each do |op|
        case op.kind
        when .allocate?
          id = op.result_id
          return unless id && fresh.add?(id)
          bytes = entry.layout.size_bytes
          return if bytes > MAIN_STACK_LIMIT - total
          total += (bytes + 7_u64) & ~7_u64
        when .initialize_field?
          field = op.field
          receiver = op.receiver_id
          return unless field && receiver && fresh.includes?(receiver) && field.owner.same_type?(owner)
          if formals && (source = op.left_id) && source != receiver
            return unless source > 0 && (formal = formals[source]?) &&
                          formal.value_id == source && formal.value_type.same_type?(field.value_type)
          else
            return unless fresh_initializer?(op, field, receiver)
          end
        when .call_int32?
          call = op.scalar_call
          receiver = op.receiver_id
          return unless receiver && fresh.includes?(receiver) && call &&
                        call.target.inventory.same?(ir.inventory) &&
                        (target = methods[call.target.method]?) && target.allocation_count == 0 &&
                        target.method.owner.same_type?(owner)
          if reference = call.reference_id
            return unless !call.projection && fresh.includes?(reference) && target.local_reference_setter
            if choice = call.choice
              choice.each_guard do |guard|
                return unless fresh.includes?(guard.then_id) && fresh.includes?(guard.else_id)
              end
            end
          else
            return unless !call.choice && target.method.result_type.kind.int32? && !target.reference_tail
            if path = call.projection
              path.each do |step|
                getter = step.target
                field = getter.reference_getter_read.try(&.field)
                return unless getter.inventory.same?(ir.inventory) && getter.method.owner.same_type?(owner) &&
                              methods.has_key?(getter.method) && field &&
                              field.value_type.same_type?(ProjectNativeInstanceValueType.reference(owner))
              end
            end
          end
        when .return_value?
          if choice = op.return_choice
            return unless caller_owned && op.left_id.nil?
            choice.each_guard do |guard|
              return unless fresh.includes?(guard.then_id) && fresh.includes?(guard.else_id)
            end
          elsif caller_owned
            return unless (selected = op.left_id) && fresh.includes?(selected)
          end
        else
          return
        end
      end
      total
    end

    # An Int32 store cannot change an ownership edge. The sealed worker
    # has its own read-only admission check and main waits through join.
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
        when .field_if?
          # The sealed field-sequence validator authenticates the structured
          # arms and their SSA operands. No address or allocation is involved.
          left = op.left_id
          right = op.right_id
          return false unless left && values.includes?(left) && (right.nil? || right == 1) &&
                              op.core_binding.try(&.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32GreaterThan))
        when .field_else?, .field_end?
          # The sealed validator checks the matching control markers.
          next
        when .field_read?, .field_write?
          field = op.field
          return false unless op.receiver_id == 0 && field && field.value_type.kind.int32? &&
                              field.owner.same_type?(klass.type_key) && fields[field.index]?.try(&.same?(field))
          if op.kind.field_write?
            value = op.left_id
            return false unless op.result_id.nil? && value && values.includes?(value)
          else
            id = op.result_id
            return false unless id && values.add?(id)
          end
        when .checked_add_int32?, .wrapping_add_int32?, .wrapping_subtract_int32?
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
