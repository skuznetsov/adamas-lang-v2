require "set"
require "./project_native_instance_emission_plan"
require "./project_native_instance_placement_analysis"

module AdamasV2
  # A single lifetime for every construction in main. This certificate has
  # no drop schedule and cannot authorize individual releases on a cycle.
  class NativeInstanceMainFrame
    getter bytes : UInt64
    getter method_frame_bytes : UInt64

    protected def initialize(
      @objects : Array(Tuple(Int32, UInt64)),
      @bytes : UInt64,
      @method_frame_bytes : UInt64,
      @factory_results : Hash(Int32, Array(UInt64)),
      @factories : Bool,
    )
    end

    def each_object(& : Int32, UInt64 ->) : Nil
      @objects.each { |id, bytes| yield id, bytes }
    end

    def each_factory_site(& : Int32, Int32, UInt64 ->) : Nil
      @factory_results.each do |result_id, sites|
        sites.each_with_index { |bytes, index| yield result_id, index, bytes }
      end
    end

    def factory_site_count(result_id : Int32) : Int32
      @factory_results[result_id]?.try(&.size) || 0
    end

    def factory_result?(result_id : Int32) : Bool
      @factory_results.has_key?(result_id)
    end

    # Any factory in the program, including one that only methods call.
    def factories? : Bool
      @factories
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
    # Methods whose objects live in the caller's frame, with the size of
    # each object and their sum after rounding.
    private alias FactoryMethods = Hash(ProjectNativeInstanceMethod, NamedTuple(sites: Array(UInt64), bytes: UInt64))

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
        return if fields.empty? || !fields.all? { |field| field.value_type.kind.int32? || field.value_type.kind.reference? || field.value_type.kind.int32_array? } ||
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
      factory_methods = FactoryMethods.new
      method_bytes = {} of ProjectNativeInstanceMethod => UInt64
      if methods.each_value.any? { |ir| ir.allocation_count > 0 }
        # The sealed joined worker cannot call an allocating method.
        return unless frame_allowed
        # A caller also holds the objects of the factories that it calls.
        factories, scalar_methods = methods.values.reject { |ir| ir.allocation_count == 0 }.partition(&.method.result_type.kind.reference?)
        # A factory leaves the objects of its own factory calls to its caller
        # too, so a called factory comes first. Its call path is shorter.
        (factories.sort_by(&.call_depth) + scalar_methods).each do |ir|
          entry = classes[ir.method.owner]?
          return unless entry && !ir.reference_tail && !ir.method.parameters.empty? &&
                        ir.method.parameters.all? { |p| !p.instance_variable && (p.value_type.kind.int32? || p.value_type.kind.reference?) }
          if ir.method.result_type.kind.reference?
            return unless ir.method.result_type.same_type?(ProjectNativeInstanceValueType.reference(ir.method.owner)) &&
                          (bytes = allocating_method_bytes(ir, classes, methods, factory_methods, caller_owned: true))
            sites = [] of UInt64
            ir.each_allocation { |_, klass| sites << classes[klass.type_key].layout.size_bytes }
            ir.operations.each { |op| op.factory_call.try { |call| sites.concat(factory_methods[call.target.method][:sites]) } }
            factory_methods[ir.method] = {sites: sites, bytes: bytes}
            # Its own frame has no objects, but the methods it calls can.
            method_bytes[ir.method] = 0_u64
            next
          end
          # Only a scalar leaves a private graph. Caller inputs outlive
          # its fields and never enter the set of writable fresh objects.
          return unless ir.method.result_type.kind.int32?
          bytes = allocating_method_bytes(ir, classes, methods, factory_methods)
          return unless bytes
          method_bytes[ir.method] = bytes
        end
        method_frame_bytes = deepest_method_bytes(method_bytes, methods) || return
      end
      # Decide capacity before admitting any frame-only operation. Never
      # downgrade a partially proved cycle to the heap drop schedule.
      frame = main_frame(instructions, classes, method_frame_bytes, factory_methods) if frame_allowed
      return if (method_frame_bytes > 0 || !factory_methods.empty?) && !frame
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
        parameters = ir.method.parameters
        if ir.method.result_type.kind.int32? && (parameters.size == 1 || ir.int32_body?)
          return unless parameters.all? { |parameter| parameter.value_type.kind.int32? && !parameter.instance_variable } &&
                        scalar_leaf?(ir, entry.klass, fields, methods)
        else
          # A forwarded result is one of two operands that main already owns.
          # Private method graphs cannot be operands, so they do not matter here.
          return unless getter_leaf?(ir, entry.klass, fields) || forwarding_leaf?(ir) ||
                        (frame && reference_tail_leaf?(ir, fields, methods))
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
          # Only the heap schedule needs to know which object a field holds.
          # In the frame proof every object stays live and every store keeps
          # the field's declared type, so a getter needs only that type.
          field_links = nil.as(Hash(Int32, Int32)?)
          initializer.field_writes.each do |write|
            field = write.field
            if write.zero_fill?
              return unless write.receiver_id == 0 && field.value_type.kind.int32_array?
              next
            end
            return unless write.receiver_id == 0 && write.value_id >= 0 &&
                          (formal = formals[write.value_id]?) && formal.value_id == write.value_id &&
                          formal.value_type.same_type?(field.value_type)
            if write.value_id == 0
              return unless frame && field.value_type.kind.reference?
              next
            end
            argument = arguments[write.value_id - 1]?
            if field.value_type.kind.int32?
              return unless argument.is_a?(Int32)
            elsif field.value_type.kind.reference?
              return unless argument.is_a?(ProjectNativeInstanceRootRef) && (child = roots[argument.slot]?) &&
                            field.value_type.same_type?(ProjectNativeInstanceValueType.reference(child.type_key))
              (field_links ||= {} of Int32 => Int32)[field.index] = argument.slot unless frame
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
          if frame && ir.allocation_count > 0
            return unless ir.same?(methods[ir.method]?) && ir.method.owner.same_type?(klass.type_key)
            # Check every actual before publishing either kind of result.
            return unless allocation_arguments?(instruction, ir, plan, roots, origins, scalars)
            if ir.method.result_type.kind.int32?
              return unless scalars.add?(instruction.result_id)
              next
            end
            return unless factory_methods.has_key?(ir.method)
            return unless bind_witness(instruction.result_id, klass, roots, origins)
          elsif frame && ir.reference_tail
            arg = instruction.argument.as?(ProjectNativeInstanceReference)
            arg_id = arg && resolve(arg, roots, origins)
            # The catalog check above covers the emitted body and every
            # method it can reach, so the counter value does not matter.
            return unless arg_id && instruction.class == ProjectNativeInstanceInvocation &&
                          (callee = catalog_target(ir, methods)) && callee.reference_tail &&
                          ir.method.owner.same_type?(klass.type_key) &&
                          instruction.argument_count == 1 && instruction.counter &&
                          plan.invocation_root_slot(instruction.result_id).nil? &&
                          callee.method.parameters[0].value_type.same_type?(ProjectNativeInstanceValueType.reference(roots[arg_id].type_key)) &&
                          scalars.add?(instruction.result_id)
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
            if frame
              return unless (key = field.value_type.nominal_key) && (entry = classes[key]?) &&
                            bind_witness(instruction.result_id, entry.klass, roots, origins)
            else
              return unless (child = children[id]?.try(&.[field.index]?))
              last_use[id] = index
              last_use[child] = index
              origins[instruction.result_id] = child
            end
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
            if frame
              # The object's type is known but not which object it is.
              return unless (key = field.value_type.nominal_key) && (entry = classes[key]?)
              owner = entry.klass
            else
              child = children[id]?.try(&.[field.index]?)
              return unless child && (owner = roots[child]?)
            end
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
      factory_methods : FactoryMethods,
    ) : NativeInstanceMainFrame?
      objects = [] of Tuple(Int32, UInt64)
      factory_results = {} of Int32 => Array(UInt64)
      total = 0_u64
      instructions.each do |instruction|
        case instruction
        when ProjectNativeInstanceConstructInstruction
          entry = classes[instruction.klass.type_key]?
          return unless entry
          bytes = entry.layout.size_bytes
          objects << {instruction.logical_object_id, bytes}
          # Layout validation bounds the rounding.
          bytes = (bytes + 7_u64) & ~7_u64
        when ProjectNativeInstanceInvocation
          next unless factory = factory_methods[instruction.method_ir.method]?
          id = instruction.result_id
          return unless id >= 0 && !factory_results.has_key?(id) && factory[:sites].size == instruction.method_ir.shared_root_offset
          factory_results[id] = factory[:sites]
          # Charge every site, even when a runtime choice returns only one.
          bytes = factory[:bytes]
        else
          next
        end
        return if bytes > MAIN_STACK_LIMIT - method_frame_bytes - total
        total += bytes
      end
      return if objects.empty?
      NativeInstanceMainFrame.new(objects, total, method_frame_bytes, factory_results, !factory_methods.empty?)
    end

    # The object a getter or factory returns is known only by its class. Root
    # and result IDs are separate nonnegative namespaces, so the frame proof
    # keeps these witnesses at negative IDs.
    private def self.bind_witness(
      result_id : Int32,
      klass : ProjectNativeInstanceClass,
      roots : Hash(Int32, ProjectNativeInstanceClass),
      origins : Hash(Int32, Int32),
    ) : Bool
      witness = -1 - result_id
      return false if result_id < 0 || roots.has_key?(witness)
      roots[witness] = klass
      origins[result_id] = witness
      true
    end

    private def self.allocation_arguments?(
      invocation : ProjectNativeInstanceInvocation,
      ir : ProjectNativeInstanceMethodIR,
      plan : ProjectNativeInstanceEmissionPlan,
      roots : Hash(Int32, ProjectNativeInstanceClass),
      origins : Hash(Int32, Int32),
      scalars : Set(Int32),
    ) : Bool
      formals = ir.formals
      return false unless invocation.class == ProjectNativeInstanceInvocation && ir.inventory.same?(plan.program.inventory) &&
                          invocation.argument_count == formals.size - 1 && invocation.counter.nil? &&
                          (base = plan.invocation_root_slot(invocation.result_id))
      result_slot = plan.invocation_result_root_slot(invocation.result_id)
      if ir.method.result_type.kind.int32? || ir.return_choice
        return false unless result_slot.nil?
      else
        return false unless (index = ir.returned_allocation_index) && result_slot == base + index
      end
      invocation.argument_count.times do |index|
        formal = formals[index + 1]
        return false unless formal.value_id == index + 1
        argument = invocation.argument_at(index)
        case argument
        when Int32
          return false unless formal.value_type.kind.int32?
        when ProjectNativeInstanceScalarRef
          return false unless formal.value_type.kind.int32? && scalars.includes?(argument.value_id)
        when ProjectNativeInstanceReference
          id = resolve(argument, roots, origins)
          return false unless id && (klass = roots[id]?) &&
                              formal.value_type.same_type?(ProjectNativeInstanceValueType.reference(klass.type_key))
        else
          return false
        end
      end
      true
    end

    # A tail method optionally stores its reference formal in the receiver,
    # then returns a literal or passes the same receiver and reference to
    # another tail method. Neither pointer leaves the program's own frames,
    # whichever stores run and however deep the recursion goes.
    private def self.reference_tail_leaf?(
      ir : ProjectNativeInstanceMethodIR,
      fields : Array(ProjectNativeInstanceField),
      methods : MethodCatalog,
    ) : Bool
      tail = ir.reference_tail
      method = ir.method
      parameters = method.parameters
      return false unless tail && ir.operations.empty? && method.result_type.kind.int32? && parameters.size == 2 &&
                          parameters.none?(&.instance_variable) && parameters[0].value_type.kind.reference? &&
                          parameters[1].value_type.kind.int32?
      if store = tail.store
        field = store.field
        return false unless field.owner.same_type?(method.owner) && fields[field.index]?.try(&.same?(field)) &&
                            field.value_type.same_type?(parameters[0].value_type)
      end
      if call = tail.call
        # The target has its own catalog entry and passes this same check.
        target = call.target
        return false unless methods[target]?.try(&.reference_tail) && target.owner.same_type?(method.owner) &&
                            target.parameters.size == 2 && target.parameters[0].value_type.same_type?(parameters[0].value_type)
      end
      true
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
                          (method.parameters.size == 1 || ir.int32_body?) &&
                          method.parameters.all?(&.value_type.kind.int32?) &&
                          call.counter.nil? && call.argument_count == method.parameters.size
      call.argument_count.times.all? do |index|
        arg = call.argument_at(index)
        arg.is_a?(Int32) || (arg.is_a?(ProjectNativeInstanceScalarRef) && scalars.includes?(arg.value_id))
      end
    end

    # Nested callers keep their objects while a callee runs. Charge the
    # largest sum on any call path, not the largest single method. A cycle has
    # no such bound, so refuse it here even though lowering cannot build one.
    private def self.deepest_method_bytes(own : Hash(ProjectNativeInstanceMethod, UInt64), methods : MethodCatalog) : UInt64?
      deepest = {} of ProjectNativeInstanceMethod => UInt64
      open = Set(ProjectNativeInstanceMethod).new
      own.each_key do |start|
        pending = [start]
        while method = pending.last?
          if deepest.has_key?(method)
            pending.pop
            next
          end
          targets = methods[method].operations.compact_map do |op|
            target = (op.scalar_call || op.factory_call).try(&.target)
            target.method if target && target.allocation_count > 0
          end
          if open.add?(method)
            targets.each do |target|
              next if deepest.has_key?(target)
              return if open.includes?(target) || !own.has_key?(target)
              pending << target
            end
            next
          end
          nested = targets.max_of? { |target| deepest[target] } || 0_u64
          return if own[method] > MAIN_STACK_LIMIT - nested
          deepest[method] = own[method] + nested
          open.delete(method)
          pending.pop
        end
      end
      deepest.each_value.max? || 0_u64
    end

    # All fresh objects of a call end together, so each can hold another
    # one. A formal is an object of main, which outlives all of them or, if
    # the caller keeps the result, ends with it.
    private def self.stored_object_outlives?(
      id : Int32,
      stored : ProjectNativeInstanceTypeKey,
      fresh : Hash(Int32, ProjectNativeInstanceTypeKey),
      formals : Array(ProjectNativeInstanceIRFormal),
    ) : Bool
      return true if fresh[id]?.try(&.same_type?(stored))
      return false if id <= 0
      formal = formals[id]?
      return false unless formal && formal.value_id == id
      formal.value_type.nominal_key.try(&.same_type?(stored)) == true
    end

    # Both storage regions may borrow typed formals from main. The sealed
    # plan follows every link choice and permits a formal only at the last
    # projection step. Only a scalar read can consume that borrowed receiver.
    private def self.allocating_method_bytes(
      ir : ProjectNativeInstanceMethodIR,
      classes : Hash(ProjectNativeInstanceTypeKey, ProjectNativeInstancePlannedClass),
      methods : MethodCatalog,
      factory_methods : FactoryMethods,
      *,
      caller_owned : Bool = false,
    ) : UInt64?
      return unless ir.allocation
      formals = ir.formals
      total = 0_u64
      # Sites can create different classes. Size and check each by its own.
      fresh = {} of Int32 => ProjectNativeInstanceTypeKey
      constructed = Set(Int32).new
      operations = ir.operations
      operations.each_with_index do |op, index|
        case op.kind
        when .allocate?
          id = op.result_id
          klass = operations[index + 1]?.try(&.initializer).try(&.klass)
          return unless id && !fresh.has_key?(id) && klass && (entry = classes[klass.type_key]?)
          fresh[id] = klass.type_key
          constructed << id
          bytes = entry.layout.size_bytes
          return if bytes > MAIN_STACK_LIMIT - total
          total += (bytes + 7_u64) & ~7_u64
        when .initialize_field?
          field = op.field
          receiver = op.receiver_id
          return unless field && receiver && (owner = fresh[receiver]?) && field.owner.same_type?(owner)
          source = op.left_id
          if field.value_type.kind.int32_array?
            return unless source.nil? && op.initializer_scalar.nil?
          elsif op.initializer_scalar
            return unless field.value_type.kind.int32? && source.nil?
          elsif source == receiver
            return unless field.value_type.same_type?(ProjectNativeInstanceValueType.reference(owner))
          elsif source && (object = fresh[source]?)
            # Both objects end together, with the method or with main.
            return unless field.value_type.same_type?(ProjectNativeInstanceValueType.reference(object))
          else
            return unless source && source > 0 && (formal = formals[source]?) &&
                          formal.value_id == source && formal.value_type.same_type?(field.value_type)
          end
        when .call_int32?
          call = op.scalar_call
          receiver = op.receiver_id
          return unless receiver && (owner = fresh[receiver]?) && call &&
                        call.target.inventory.same?(ir.inventory) &&
                        (target = catalog_target(call.target, methods))
          # Main charges the deepest path from any allocating scalar method.
          # A factory keeps its objects in main's frame, so it adds nothing
          # to the path of a method that it calls.
          return if target.allocation_count > 0 && (call.reference_id || call.projection)
          if reference = call.reference_id
            # The argument and every arm must have the class of the field
            # that the setter stores. Each can also be a formal, since its
            # object stays in main's frame as long as any factory result.
            return unless !call.projection && call.several.nil? && target.method.owner.same_type?(owner) &&
                          (stored = target.local_reference_setter.try(&.field.value_type.nominal_key)) &&
                          stored_object_outlives?(reference, stored, fresh, formals)
            if choice = call.choice
              choice.each_guard do |guard|
                return unless stored_object_outlives?(guard.then_id, stored, fresh, formals) &&
                              stored_object_outlives?(guard.else_id, stored, fresh, formals)
              end
            end
          else
            return unless !call.choice && target.method.result_type.kind.int32? && !target.reference_tail &&
                          call.argument_count == target.method.parameters.size && (call.several.nil? || !call.projection)
            projected_owner = owner
            if path = call.projection
              return unless target.projected_scalar_read
              path.each do |step|
                return unless (getter = catalog_target(step.target, methods)) && getter.inventory.same?(ir.inventory) &&
                              getter.method.owner.same_type?(projected_owner) &&
                              (field = getter.reference_getter_read.try(&.field)) &&
                              step.target.reference_getter_read.try(&.field).try(&.same?(field)) &&
                              (nominal = field.value_type.nominal_key)
                projected_owner = nominal
              end
            end
            return unless target.method.owner.same_type?(projected_owner)
          end
        when .call_factory?
          call = op.factory_call
          id = op.result_id
          receiver = op.receiver_id
          return unless call && id && !fresh.has_key?(id) && receiver && (owner = fresh[receiver]?) &&
                        (target = catalog_target(call.target, methods)) && target.method.owner.same_type?(owner) &&
                        (factory = factory_methods[target.method]?) && call.size == target.method.parameters.size
          # The result can keep any reference argument.
          return unless call.each_with_index.all? do |argument, i|
                          type = target.method.parameters[i].value_type
                          next true unless nominal = type.nominal_key
                          argument.reference_id.try { |value| stored_object_outlives?(value, nominal, fresh, formals) }
                        end
          return if factory[:bytes] > MAIN_STACK_LIMIT - total
          total += factory[:bytes]
          fresh[id] = owner
        when .return_value?
          if choice = op.return_choice
            return unless caller_owned && op.left_id.nil?
            choice.each_guard do |guard|
              return unless constructed.includes?(guard.then_id) && fresh[guard.then_id].same_type?(ir.method.owner) &&
                            constructed.includes?(guard.else_id) && fresh[guard.else_id].same_type?(ir.method.owner)
            end
          elsif caller_owned
            return unless (selected = op.left_id) && constructed.includes?(selected) && fresh[selected].same_type?(ir.method.owner)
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
      methods : MethodCatalog,
    ) : Bool
      return false if ir.reference_tail || ir.allocation_count != 0
      values = Set.new(1..ir.method.parameters.size) # Int32 arguments; receiver is formal 0
      operations = ir.operations
      return false if operations.empty?
      operations.each_with_index do |op, index|
        case op.kind
        when .field_if?, .loop_condition?, .condition_test?
          # The sealed body validators authenticate the structured arms, the
          # loops, and their SSA operands. No address or allocation is involved.
          left = op.left_id
          right = op.right_id
          binding = op.core_binding
          return false unless left && values.includes?(left) && (right.nil? || values.includes?(right)) &&
                              binding && binding.operation.int32_comparison? && binding.authorized_for?(ir.inventory, binding.operation)
        when .field_else?, .field_end?, .loop_start?, .loop_forever?, .loop_end?, .jump?, .jump_label?
          # The sealed validator checks the matching control markers.
          next
        when .constant_int32?, .local_read?
          id = op.result_id
          return false unless id && values.add?(id)
        when .local_write?
          value = op.left_id
          return false unless value && values.includes?(value)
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
        when .array_read?, .array_write?
          # The index check keeps the access inside the field, and an element
          # is never a reference.
          field = op.field
          element = op.left_id
          return false unless op.receiver_id == 0 && field && field.value_type.kind.int32_array? &&
                              field.owner.same_type?(klass.type_key) && fields[field.index]?.try(&.same?(field)) &&
                              element && values.includes?(element)
          if op.kind.array_write?
            value = op.right_id
            return false unless op.result_id.nil? && value && values.includes?(value) &&
                                op.core_binding.try(&.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32ArrayWrite))
          else
            id = op.result_id
            return false unless op.right_id.nil? && id && values.add?(id) &&
                                op.core_binding.try(&.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32ArrayRead))
          end
        when .int32_arithmetic?
          id = op.result_id
          left = op.left_id
          right = op.right_id
          return false unless id && left && right && values.includes?(left) && values.includes?(right) && values.add?(id)
        when .inner_call?
          # The catalog has the body that runs, and it gets the same check. So
          # the callee changes no ownership edge either. The receiver keeps the
          # object in its field alive, and no method on the way stores another
          # one there.
          owner = klass.type_key
          if op.kind.call_field?
            field = op.field
            return false unless field && field.owner.same_type?(owner) && fields[field.index]?.try(&.same?(field)) &&
                                field.value_type.kind.reference? && (owner = field.value_type.nominal_key)
          end
          id = op.result_id
          call = op.inner_call
          callee = call.try { |entry| methods[entry.target.method]? }
          return false unless op.receiver_id == 0 && call && callee && callee.allocation_count == 0 && callee.reference_tail.nil? &&
                              callee.method.owner.same_type?(owner) && callee.method.result_type.kind.int32? &&
                              callee.method.parameters.size == call.size &&
                              call.all? { |argument| values.includes?(argument) } && id && values.add?(id)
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
