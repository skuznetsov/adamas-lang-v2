require "./project_native_instance_emission_plan"
require "./native_instance_optimization"
require "./native_instance_integer_ranges"
require "./llvm_native_instance_ownership"
require "./native_instance_method_frames"

module AdamasV2
  class NativeInstanceEmissionError < Exception
    getter code : String

    def initialize(@code : String, message : String)
      super(message)
    end
  end

  private class NativeFieldBranch
    getter prefix : String
    property then_predecessor : String?
    property else_predecessor : String?

    def initialize(@prefix : String)
    end
  end

  # Emits LLVM IR only from the issued source-operation stream and its exact
  # target/layout/runtime plan. No fixture names, values, paths, or object
  # counts are recognized here.
  class LLVMNativeInstanceEmitter
    # Only v1 walks the physical prefix. Bound its per-site IR expansion.
    private INLINE_ROOT_LIMIT = 8

    @plan : ProjectNativeInstanceEmissionPlan
    @program : ProjectNativeInstanceProgram
    @lines : Array(String?)
    @ownership : LLVMNativeInstanceOwnership?
    @main_values : Hash(Int32, String)
    @selected_roots : Hash(Int32, String)
    # Main has one success path. Earlier slot expressions dominate later
    # getters. Keep only predicates and slot addresses across collections.
    private record SlotComparison, selected : String, key : String do
      def llvm : String
        "icmp eq ptr #{selected}, #{key}"
      end
    end

    private record SlotDisjunction, left : String, right : String do
      def llvm : String
        "or i1 #{left}, #{right}"
      end
    end

    private record SlotSelection, condition : String, on_true : String, on_false : String do
      def llvm : String
        "select i1 #{condition}, ptr #{on_true}, ptr #{on_false}"
      end
    end

    private alias SlotExpression = SlotComparison | SlotDisjunction | SlotSelection
    private record SlotDefinition, name : String, order : Int32
    private alias SlotValues = Hash(SlotExpression, SlotDefinition)
    @choice_values = SlotValues.new
    @next_check : Int32
    @next_bool_store : Int32
    @next_field_branch : Int32
    private record LinkCondition, name : String, line : Int32, definition : String
    @link_conditions = {} of Tuple(Int32, Int32) => LinkCondition
    @current_block : String

    def self.emit(
      plan : ProjectNativeInstanceEmissionPlan,
      optimization : NativeInstanceOptimizationMode = NativeInstanceOptimizationMode::Direct,
      *,
      max_choice_visits : Int32 = NativeInstanceGraphLifetime::MAX_CHOICE_VISITS,
    ) : String
      emit_with_runtime(plan, optimization, max_choice_visits: max_choice_visits)[:ir]
    end

    # Link exactly the runtime selected by the same validated ownership proof
    # that emitted the module. No second analysis or inspection of IR text.
    def self.emit_with_runtime(
      plan : ProjectNativeInstanceEmissionPlan,
      optimization : NativeInstanceOptimizationMode = NativeInstanceOptimizationMode::Direct,
      *,
      max_choice_visits : Int32 = NativeInstanceGraphLifetime::MAX_CHOICE_VISITS,
    ) : NamedTuple(ir: String, requires_collector: Bool)
      unless plan.class == ProjectNativeInstanceEmissionPlan
        raise NativeInstanceEmissionError.new("InvalidPlan", "native instance emission requires an exact emission plan")
      end
      use_ranges = optimization.removes_proven_checks?
      # Validate the sealed input before either storage strategy emits code.
      ownership = NativeInstanceOwnership.for_emission(plan, elide: optimization.elide_local_ownership?)
      unless ownership
        # Release requests ownership elision. Without a proof, preserve the
        # exact collector schedule, including any profile-specific root work.
        optimization = NativeInstanceOptimizationMode::Direct if optimization.elide_local_ownership?
        if !optimization.direct? || plan.runtime_facts.clears_roots_after_last_use?
          fields = NativeInstanceOptimizationSchedule.run(plan, optimization, max_choice_visits: max_choice_visits)
        end
        if optimization.field_forwarding_enabled?
          references = NativeInstanceOptimizationSchedule.reference_forwards(plan, optimization)
          choices = NativeInstanceOptimizationSchedule.choice_forwards(plan, optimization)
        end
      end
      ir = new(plan, fields, references, choices, optimization, ownership, use_ranges).emit
      {ir: ir, requires_collector: ownership.nil?}
    rescue error : ProjectNativeInstanceEmissionPlanError
      raise NativeInstanceEmissionError.new(error.code, error.message.not_nil!)
    end

    private def initialize(
      @plan : ProjectNativeInstanceEmissionPlan,
      @field_schedule : NativeInstanceOptimizationResult?,
      @forwarded_references : Hash(ProjectNativeInstanceInvocation, ProjectNativeInstanceReference)?,
      @forwarded_choices : Hash(ProjectNativeInstanceInvocation, ProjectNativeInstanceChoiceOrigin)?,
      @optimization : NativeInstanceOptimizationMode,
      ownership : NativeInstanceOwnership | NativeInstanceMainFrame | Nil,
      @use_ranges : Bool,
    )
      @program = @plan.program
      # Each selective policy publishes once per generation. A later
      # generation can use the same address only after a volatile clear.
      @walk_root_prefix = !ownership && !@plan.runtime_facts.publishes_roots_once?
      @lines = [] of String?
      @ownership = LLVMNativeInstanceOwnership.new(ownership, @optimization.elide_local_ownership?, @lines) if ownership
      @contract_frames = NativeInstanceOwnership.contract_frames(@plan)
      @all_methods_on_stack = ownership.is_a?(NativeInstanceMainFrame) && ownership.method_frame_bytes > 0
      @main_values = {} of Int32 => String
      @selected_roots = {} of Int32 => String
      @next_check = 0
      @next_bool_store = 0
      @next_field_branch = 0
      @current_block = "entry"
    end

    def emit : String
      target = @plan.runtime_facts.target_facts
      @lines << "source_filename = \"adamas-v2-native-instance\""
      @lines << "target datalayout = \"#{target.llvm_data_layout}\""
      @lines << "target triple = \"#{target.normalized_llvm_triple}\""
      @lines << ""
      @plan.planned_classes.each do |planned|
        fields = planned.klass.fields
        unless !fields.empty? && fields.all? { |field| field.value_type.scalar? || field.value_type.kind.reference? || field.value_type.kind.int32_array? }
          raise NativeInstanceEmissionError.new("UnsupportedRecordShape", "instance emitter requires Int32, Bool, strong-reference or Int32 array fields")
        end
        carriers = fields.join(", ") { |field| field_carrier(field.value_type) }
        @lines << "%#{type_name(planned)} = type { i32, #{carriers} }"
      end
      joined_thread = @program.joined_thread
      foreign_retention = @program.foreign_retention
      if joined_thread
        @lines << "%thread_context = type { ptr, i32 }"
      end
      root_count = physical_root_count
      raise NativeInstanceEmissionError.new("EmptyProgram", "instance program has no rooted objects") if root_count <= 0
      @lines << "@instance_roots = internal global [#{root_count} x ptr] zeroinitializer" unless @ownership
      @lines << "@fmt_int32_line = private unnamed_addr constant [4 x i8] c\"%d\\0A\\00\", align 1"
      if @program.outputs.any?(&.binding.argument_kind.bool?)
        @lines << "@bool_true_line = private unnamed_addr constant [6 x i8] c\"true\\0A\\00\", align 1"
        @lines << "@bool_false_line = private unnamed_addr constant [7 x i8] c\"false\\0A\\00\", align 1"
      end
      @lines << ""
      if ownership = @ownership
        ownership.declarations(!joined_thread.nil?)
      else
        @lines << "declare void @#{@plan.runtime_facts.initialize_symbol}()"
        @lines << "declare ptr @#{@plan.runtime_facts.scanned_allocation_symbol}(i64)"
        @lines << "declare void @#{@plan.runtime_facts.root_registration_symbol}(ptr, ptr)"
      end
      {"sadd", "ssub", "smul"}.each { |name| @lines << "declare { i32, i1 } @llvm.#{name}.with.overflow.i32(i32, i32)" }
      @lines << "declare void @llvm.trap()"
      if @plan.planned_classes.any?(&.klass.fields.any?(&.value_type.kind.int32_array?))
        @lines << "declare void @llvm.memset.p0.i64(ptr, i8, i64, i1 immarg)"
        # An index inside the array is the expected case.
        @lines << "!0 = !{!\"branch_weights\", i32 2000, i32 1}"
      end
      @lines << "declare i32 @printf(ptr, ...)"
      if joined_thread
        @lines << "declare i32 @#{thread_api}_create(ptr, ptr, ptr, ptr)"
        @lines << "declare i32 @#{thread_api}_join(ptr, ptr)"
      end
      if foreign_retention
        @lines << "declare ptr @GC_base(ptr)"
        @lines << "declare i32 @pthread_key_create(ptr, ptr)"
        @lines << "declare i32 @pthread_setspecific(i64, ptr)"
        @lines << "declare ptr @pthread_getspecific(i64)"
        @lines << "declare i32 @pthread_key_delete(i64)"
      end
      if joined_thread || foreign_retention
        @lines << "declare void @exit(i32) noreturn"
      end
      @lines << ""
      emit_methods
      emit_thread_entry(joined_thread) if joined_thread
      if @walk_root_prefix && root_count > INLINE_ROOT_LIMIT
        emit_root_walk(republish: true)
        emit_root_walk(republish: false)
      end
      emit_main
      String.build do |io|
        @lines.each { |line| io << line << '\n' if line }
      end
    end

    private def emit_methods : Nil
      @plan.method_irs.each_with_index do |ir, method_index|
        planned = @plan.class_for(ir.method.owner)
        if tail = ir.reference_tail
          emit_reference_tail_method(ir, planned, method_index, tail)
          next
        end
        formals = ir.formals
        allocation = ir.allocation
        factory_site_count = caller_owned_factory_site_count(ir)
        factory_result = factory_site_count > 0
        factory_returns_pointer = returns_caller_pointer?(ir, factory_site_count)
        method_roots = uses_method_roots?(ir) && !factory_result
        result_type = if factory_returns_pointer
                        "ptr"
                      elsif allocation && ir.method.result_type.kind.reference? && !ir.return_choice
                        "void"
                      else
                        method_type(ir.method.result_type)
                      end
        # The plan seals the receiver at zero and each source formal in order.
        values = {0 => "%receiver"} of Int32 => String
        @lines << String.build do |line|
          line << "define internal #{result_type} @#{@plan.method_symbol(ir)}(ptr %receiver"
          formals.each do |formal|
            id = formal.value_id
            next if id == 0
            name = id == 1 ? "%argument" : "%argument_#{id}"
            values[id] = name
            line << ", " << method_type(formal.value_type) << ' ' << name
          end
          if factory_result
            factory_site_count.times do |site_index|
              line << ", ptr " << factory_result_storage_argument(site_index)
            end
          end
          line << ", ptr %result_root" if allocation && method_roots
          line << ") {"
        end
        @lines << "entry:"
        # Sites can create different classes, and each needs its own layout.
        sites = {} of Int32 => ProjectNativeInstancePlannedClass
        ir.each_allocation { |site, klass| sites[site.result_id.not_nil!] = @plan.class_for(klass.type_key) }
        if allocation && stack_method?(ir) && !factory_result
          # All links between fresh objects stay in this invocation.
          # Reserve distinct storage per site. Header and
          # field initialization still run at the original source operations.
          sites.each do |id, site|
            next if virtual_allocation?(ir, id)
            @lines << "  #{value_name(id)} = alloca i8, i64 #{site.layout.size_bytes}, align 8"
          end
          ir.operations.each { |operation| emit_factory_storage(operation) }
        end
        @current_block = "entry"
        @next_field_branch = 0
        @link_conditions.clear
        field_pointers = {} of ProjectNativeInstanceField => String
        allocated_pointers = {} of Int32 => Hash(ProjectNativeInstanceField, String)
        allocation_roots = {} of Int32 => String
        allocation_index = 0
        factory_root = ir.allocation_count
        branches = [] of NativeFieldBranch
        # Forwarded values belong to this allocating method and its call sites.
        scalar_fields = @field_schedule.try { |schedule| schedule if schedule.scalarized?(ir) }
        forwarded_writes = nil
        forwarded_merges = nil
        operations = ir.operations
        # LLVM turns these slots into values. One per local keeps the frame
        # independent of the number of iterations.
        operations.compact_map(&.local_slot).uniq!.each do |slot|
          @lines << "  #{local_slot(slot)} = alloca i32, align 4"
        end
        operations.compact_map { |operation| operation.receiver_id if image_call(operation) }.uniq!.each do |id|
          @lines << "  #{receiver_image(id)} = alloca %#{type_name(sites[id])}, align 8"
        end
        loops = [] of String
        facts = NativeInstanceIntegerRanges.find(ir) if @use_ranges
        checked_positions = {} of ProjectNativeInstanceIROperation => String
        # A pointer first computed in one arm cannot be reused in its sibling.
        if ir.int32_body? || operations.any?(&.kind.field_if?)
          operations.each do |operation|
            next unless operation.kind.field_read? || operation.kind.field_write? || operation.kind.array_read? || operation.kind.array_write? || operation.kind.call_field?
            receiver_field_pointer(operation, planned, method_index, field_pointers)
          end
        end
        operations.each_with_index do |operation, position|
          # Publish dirty scalar fields before the next GC request or normal return.
          if scalar_fields && method_roots && (operation.kind.allocate? || operation.kind.return_value?)
            scalar_fields.materializations_before(operation).each do |entry|
              stored = forwarded_source_value(entry.source, values, forwarded_writes, forwarded_merges)
              emit_local_field_store(sites[entry.receiver_id], allocated_pointers, values, method_index, formals.size, entry.receiver_id, entry.field, stored)
            end
          end
          case operation.kind
          when .field_if?
            branches << emit_field_if(ir, operation, values)
          when .field_else?
            emit_field_else(branches)
          when .field_end?
            emit_field_end(branches)
          when .loop_start?
            loops << emit_loop_start
          when .loop_condition?
            emit_loop_condition(ir, operation, values, loops)
          when .loop_forever?
            # Only a jump leaves this loop.
          when .loop_end?
            emit_loop_end(loops)
          when .condition_test?
            emit_condition_test(ir, operation, values)
          when .jump?
            emit_jump(operation)
          when .jump_label?
            emit_jump_label(operation)
          when .constant_int32?
            values[operation.result_id.not_nil!] = operation.literal.not_nil!.to_s
          when .local_read?
            result_id = operation.result_id.not_nil!
            values[result_id] = value_name(result_id)
            @lines << "  #{values[result_id]} = load i32, ptr #{local_slot(operation.local_slot.not_nil!)}, align 4"
          when .local_write?
            @lines << "  store i32 #{value(values, operation.left_id)}, ptr #{local_slot(operation.local_slot.not_nil!)}, align 4"
          when .field_read?, .field_write?
            field_pointer = receiver_field_pointer(operation, planned, method_index, field_pointers)
            field = operation.field.not_nil!
            if operation.kind.field_write?
              emit_field_store(planned, field, field_pointer, value(values, operation.left_id))
              next
            end
            result = value_name(operation.result_id || raise NativeInstanceEmissionError.new("MissingResult", "field read has no SSA result"))
            emit_field_load(planned, field, field_pointer, result)
            values[operation.result_id.not_nil!] = result
          when .array_read?, .array_write?
            earlier = facts.try(&.positions[operation]?)
            element = emit_array_element(ir, operation, planned, values, method_index, field_pointers, checked_positions, earlier)
            if operation.kind.array_write?
              @lines << "  store i32 #{value(values, operation.right_id)}, ptr #{element}, align 4"
            else
              result_id = operation.result_id || raise NativeInstanceEmissionError.new("MissingResult", "array read has no SSA result")
              values[result_id] = value_name(result_id)
              @lines << "  #{values[result_id]} = load i32, ptr #{element}, align 4"
            end
          when .int32_arithmetic?
            result_id = operation.result_id || raise NativeInstanceEmissionError.new("MissingResult", "integer arithmetic has no SSA result")
            fits = facts.try(&.fitting.includes?(operation)) || false
            emit_arithmetic(ir, operation.kind, operation.core_binding, value(values, operation.left_id), value(values, operation.right_id), value_name(result_id), method_index, fits, facts.try(&.single.includes?(operation)) || false)
            values[result_id] = value_name(result_id)
          when .inner_call?
            result_id = operation.result_id || raise NativeInstanceEmissionError.new("MissingResult", "call of an Int32 method has no SSA result")
            call = operation.inner_call || raise NativeInstanceEmissionError.new("MissingCall", "call of an Int32 method has no sealed target")
            receiver = "%receiver"
            if operation.kind.call_field?
              receiver = "#{value_name(result_id)}_receiver"
              @lines << "  #{receiver} = load ptr, ptr #{receiver_field_pointer(operation, planned, method_index, field_pointers)}, align 8"
            end
            arguments = call.map { |argument| ", i32 #{value(values, argument)}" }
            values[result_id] = value_name(result_id)
            @lines << "  #{values[result_id]} = call i32 @#{@plan.method_symbol(call.target)}(ptr #{receiver}#{arguments.join})"
          when .allocate?
            result_id = operation.result_id || raise NativeInstanceEmissionError.new("MissingResult", "method allocation has no SSA result")
            emit_constructor_arguments(ir, operations, position + 1, values, method_index)
            next if virtual_allocation?(ir, result_id)
            raw = if factory_result
                    if allocation_index >= ir.allocation_count
                      raise NativeInstanceEmissionError.new("InvalidFactoryResult", "factory emitted more allocation sites than caller storage provides")
                    end
                    factory_result_storage_argument(allocation_index)
                  else
                    value_name(result_id)
                  end
            suffix = allocation_index == 0 ? "method_#{method_index}" : "method_#{method_index}_alloc_#{result_id}"
            unless stack_method?(ir) || factory_result
              emit_allocation(sites[result_id].layout, raw, suffix)
              root = "%result_root"
              if allocation_index > 0
                root = "%result_root_#{result_id}"
                @lines << "  #{root} = getelementptr inbounds ptr, ptr %result_root, i64 #{allocation_index}"
              end
              allocation_roots[result_id] = root
              @lines << "  store volatile ptr #{raw}, ptr #{root}"
            end
            emit_object_header(sites[result_id], raw, suffix)
            allocated_pointers[result_id] = {} of ProjectNativeInstanceField => String
            values[result_id] = raw
            allocation_index += 1
          when .initialize_field?
            field = operation.field || raise NativeInstanceEmissionError.new("UnsupportedInitializer", "field initialization has no source-owned field")
            receiver_id = operation.receiver_id || raise NativeInstanceEmissionError.new("MissingReceiver", "initializer has no receiver")
            next if virtual_allocation?(ir, receiver_id)
            # Keep reference initialization at its original point, including
            # self edges. Only scalar stores have a deferred materialization.
            next if scalar_fields && field.value_type.scalar?
            if field.value_type.kind.int32_array?
              emit_zero_fill(sites[receiver_id], field, value(values, receiver_id), local_suffix(method_index, formals.size, receiver_id))
              next
            end
            emit_local_field_store(sites[receiver_id], allocated_pointers, values, method_index, formals.size, receiver_id, field, initializer_value(operation, values))
          when .call_int32?
            call = operation.scalar_call || raise NativeInstanceEmissionError.new("MissingCall", "local allocation call has no sealed target")
            result_id = operation.result_id || raise NativeInstanceEmissionError.new("MissingResult", "local allocation call has no SSA result")
            if reference_id = call.reference_id
              if virtual_allocation?(ir, operation.receiver_id.not_nil!)
                # The closed graph proof has removed this strong store and its
                # dead literal result. Later scalar selections still need the
                # comparisons at this original control point.
                if choice = call.choice
                  register_link_conditions(ir, values, choice)
                end
                next
              end
              # Relinking is observable at the next GC boundary. The scalar
              # schedule follows the edge without replacing its strong store.
              receiver = value(values, operation.receiver_id)
              argument = if choice = call.choice
                           emit_link_choice(ir, values, choice, result_id)
                         else
                           value(values, reference_id)
                         end
              @lines << "  #{value_name(result_id)} = call i32 @#{@plan.method_symbol(call.target)}(ptr #{receiver}, ptr #{argument}, i32 #{scalar_argument(ir, values, call.argument_at(0), "%argument_#{result_id}", method_index)})"
              values[result_id] = value_name(result_id)
            elsif forwarded = @field_schedule.try { |schedule| schedule.forwards[operation]? }
              forwarded_writes ||= {} of Tuple(ProjectNativeInstanceIROperation, ProjectNativeInstanceIROperation) => String
              forwarded_merges ||= {} of NativeInstanceFieldMerge => String
              pointers = unless virtual_allocation?(ir, forwarded.receiver_id)
                allocated_pointers[forwarded.receiver_id]? || raise NativeInstanceEmissionError.new("MissingReceiver", "forwarded call receiver is not allocated")
              end
              arguments = scalar_arguments(ir, values, call, result_id, method_index)
              values[result_id] = emit_forwarded_leaf(forwarded, sites[forwarded.receiver_id], pointers, values, arguments, method_index, operation, forwarded_writes, forwarded_merges)
            else
              if image = image_call(operation)
                receiver = receiver_image(operation.receiver_id.not_nil!)
                image_fields = emit_image_entries(image, sites[operation.receiver_id.not_nil!], receiver, result_id, values, forwarded_writes, forwarded_merges)
              elsif virtual_allocation?(ir, operation.receiver_id.not_nil!)
                raise NativeInstanceEmissionError.new("MissingForward", "virtual allocation has a non-forwarded local call")
              elsif scalar_fields
                source = scalar_fields.external_receiver(operation) ||
                         raise NativeInstanceEmissionError.new("MissingForward", "scalarized method has a non-forwarded local call")
                receiver = value(values, source)
              else
                receiver = value(values, operation.receiver_id)
                if path = call.projection
                  path.each_with_index do |step, index|
                    result = index == 0 ? "%projected_#{result_id}" : "%projected_#{result_id}_#{index}"
                    step_argument = step.argument.try { |value| ", i32 #{value}" }
                    @lines << "  #{result} = call ptr @#{@plan.method_symbol(step.target)}(ptr #{receiver}#{step_argument})"
                    receiver = result
                  end
                end
              end
              arguments = "ptr #{receiver}"
              scalar_arguments(ir, values, call, result_id, method_index).each { |argument| arguments += ", i32 #{argument}" }
              if call.target.allocation
                # The catalog body fixes the calling convention for both this
                # call and main. All nested scalar calls share the last range.
                # The roots before it stay published throughout.
                callee = emitted_method(call.target)
                if uses_method_roots?(callee)
                  raise NativeInstanceEmissionError.new("MissingRoot", "nested allocating call has no caller roots") unless method_roots
                  root = "%nested_root_#{result_id}"
                  @lines << "  #{root} = getelementptr inbounds ptr, ptr %result_root, i64 #{ir.shared_root_offset}"
                  arguments += ", ptr #{root}"
                end
              end
              @lines << "  #{value_name(result_id)} = call i32 @#{@plan.method_symbol(call.target)}(#{arguments})"
              values[result_id] = value_name(result_id)
              if image && image_fields
                image.exits.each do |field|
                  emit_field_load(sites[operation.receiver_id.not_nil!], field, image_fields[field], image_exit_name(operation, field))
                end
              end
            end
          when .call_factory?
            call = operation.factory_call || raise NativeInstanceEmissionError.new("MissingCall", "factory call has no sealed target")
            result_id = operation.result_id || raise NativeInstanceEmissionError.new("MissingResult", "factory call has no SSA result")
            values[result_id] = emit_factory_call(ir, call, result_id, value(values, operation.receiver_id), values, factory_root, method_index)
            factory_root += call.target.shared_root_offset
          when .return_value?
            if choice = operation.return_choice
              targets = factory_result ? values : allocation_roots
              selected = emit_link_choice(ir, values, choice, method_index, "return_root", targets)
              @lines << "  ret ptr #{selected}"
            elsif result_type == "void"
              @lines << "  ret void"
            else
              returned = value(values, operation.left_id)
              @lines << "  ret #{result_type} #{returned}"
            end
          else
            raise NativeInstanceEmissionError.new("UnsupportedMethodOperation", "instance method IR operation is outside the emitter profile")
          end
        end
        if factory_result && (allocation_index != ir.allocation_count || factory_root != factory_site_count)
          raise NativeInstanceEmissionError.new("InvalidFactoryResult", "factory emitted fewer allocation sites than caller storage provides")
        end
        @lines << "}"
        @lines << ""
      end
    end

    private def emit_local_field_store(planned, allocated_pointers, values, method_index, first_id, receiver_id, field, stored) : Nil
      pointers = allocated_pointers[receiver_id]? || raise NativeInstanceEmissionError.new("MissingReceiver", "field receiver is not allocated")
      if pointer = pointers[field]?
        emit_field_store(planned, field, pointer, stored)
      else
        pointers[field] = emit_field_initialization(planned, field, value(values, receiver_id), stored, local_suffix(method_index, first_id, receiver_id))
      end
    end

    private def local_suffix(method_index : Int32, first_id : Int32, receiver_id : Int32) : String
      receiver_id == first_id ? "method_#{method_index}" : "method_#{method_index}_alloc_#{receiver_id}"
    end

    private def receiver_field_pointer(operation, planned, method_index, field_pointers) : String
      field = operation.field || raise NativeInstanceEmissionError.new("InvalidFieldAccess", "field operation has no source-owned field")
      unless field.owner.same_type?(planned.klass.type_key) && operation.receiver_id == 0
        raise NativeInstanceEmissionError.new("InvalidFieldAccess", "field access differs from the exact receiver owner")
      end
      field_pointers[field] ||= begin
        pointer = "%method_#{method_index}_field_#{field.index}"
        @lines << "  #{pointer} = getelementptr inbounds %#{type_name(planned)}, ptr %receiver, i32 0, i32 #{field.index + 1}"
        pointer
      end
    end

    private def initializer_value(op : ProjectNativeInstanceIROperation, caller_values : Hash(Int32, String)) : String
      case scalar = op.initializer_scalar
      in Int32                                   then scalar.to_s
      in ProjectNativeInstanceIRComputedArgument then constructor_argument_name(op)
      in Nil                                     then value(caller_values, op.left_id)
      end
    end

    # A constructor computes its arguments before it requests memory, even if
    # the object or its field is never materialized. Every later use of the
    # field takes the same value, which this point dominates.
    private def emit_constructor_arguments(
      ir : ProjectNativeInstanceMethodIR,
      operations : Array(ProjectNativeInstanceIROperation),
      index : Int32,
      values : Hash(Int32, String),
      method_index : Int32,
    ) : Nil
      while (op = operations[index]?) && op.kind.initialize_field?
        argument = op.initializer_scalar
        if argument.is_a?(ProjectNativeInstanceIRComputedArgument)
          scalar_argument(ir, values, argument, constructor_argument_name(op), method_index)
        end
        index += 1
      end
    end

    private def constructor_argument_name(op : ProjectNativeInstanceIROperation) : String
      field = op.field || raise NativeInstanceEmissionError.new("UnsupportedInitializer", "field initialization has no source-owned field")
      "%field_argument_#{op.receiver_id}_#{field.index}"
    end

    private alias PendingLink = NativeInstanceRangeSelect(String)

    # Only comparisons and pointer selects can be speculated. Both children
    # are already rooted. Setters select objects and factory returns select slots.
    private def emit_link_choice(
      ir : ProjectNativeInstanceMethodIR,
      values : Hash(Int32, String),
      choice : ProjectNativeInstanceIRReferenceChoice,
      result_id : Int32,
      prefix : String = "link_argument",
      targets : Hash(Int32, String) = values,
    ) : String
      # Validate the full tree before using path facts, even for dead arms.
      register_link_conditions(ir, values, choice)
      simplify = @optimization.field_forwarding_enabled?
      full = ProjectNativeInstanceLinkStates::GuardRange.new
      path = Hash(Int32, ProjectNativeInstanceLinkStates::GuardRange).new(full)
      pending = [{choice, :enter, full}]
      operands = [] of String | PendingLink
      result = "%#{prefix}_#{result_id}"
      index = 0
      emit = ->(guard : ProjectNativeInstanceIRReferenceChoice, yes : String, no : String, final : Bool) {
        name = final ? result : "#{result}_#{index}"
        index += 1
        @lines << "  #{name} = select i1 #{link_condition(guard)}, ptr #{yes}, ptr #{no}"
        name
      }
      until pending.empty?
        guard, phase, prior = pending.pop
        axis = guard.parameter_id
        if phase == :merge
          high, low = operands.pop, operands.pop
          if simplify
            path[axis] = prior
            path.delete(axis) if prior == full
            operands << PendingLink.join(guard, high, low) { |child| child.materialize(&emit) }
          else
            operands << emit.call(guard, high.as(String), low.as(String), guard.same?(choice))
          end
          next
        end

        # Both arms start from the parent's interval. An implied test
        # creates no binding and needs no join. Visit the false arm first.
        taken = simplify && phase == :enter ? prior.decide(guard.threshold) : nil
        if taken.nil?
          taken = phase == :then
          pending << {guard, taken ? :merge : :then, prior}
          path[axis] = prior.branch(guard.threshold, taken) if simplify
        end
        child = taken ? guard.then_choice : guard.else_choice
        if child
          pending << {child, :enter, path[child.parameter_id]}
        else
          operands << value(targets, taken ? guard.then_id : guard.else_id)
        end
      end
      root = operands.pop
      root.is_a?(PendingLink) ? root.materialize(true, &emit) : root
    end

    # Validate even unreachable guards. Reserve the original dominating
    # position so a later scalar selection can reuse a folded setter's guard.
    private def register_link_conditions(ir : ProjectNativeInstanceMethodIR, values : Hash(Int32, String), choice : ProjectNativeInstanceIRReferenceChoice) : Nil
      choice.each_guard do |guard|
        unless guard.comparison.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32GreaterThan)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "local link choice lacks authenticated Int32 comparison authority")
        end
        @link_conditions[{guard.parameter_id, guard.threshold}] ||= begin
          name = "%link_condition_#{@link_conditions.size + 1}"
          definition = "  #{name} = icmp sgt i32 #{value(values, guard.parameter_id)}, #{guard.threshold}"
          condition = LinkCondition.new(name, @lines.size, definition)
          @lines << (@optimization.field_forwarding_enabled? ? nil : definition)
          condition
        end
      end
    end

    private def link_condition(choice : ProjectNativeInstanceIRReferenceChoice) : String
      condition = @link_conditions[{choice.parameter_id, choice.threshold}]
      @lines[condition.line] ||= condition.definition
      condition.name
    end

    # A computed argument runs here even if the callee ignores it.
    private def scalar_argument(
      ir : ProjectNativeInstanceMethodIR,
      values : Hash(Int32, String),
      argument : ProjectNativeInstanceIRScalarArgument,
      result : String,
      method_index : Int32,
    ) : String
      case argument
      in Int32                         then argument.to_s
      in ProjectNativeInstanceIRFormal then value(values, argument.value_id)
      in ProjectNativeInstanceIRComputedArgument
        left = scalar_argument(ir, values, argument.left, result, method_index)
        right = scalar_argument(ir, values, argument.right, result, method_index)
        emit_arithmetic(ir, argument.kind, argument.core_binding, left, right, result, method_index)
        result
      end
    end

    private def scalar_arguments(ir, values, call, result_id, method_index) : Array(String)
      Array.new(call.argument_count) do |index|
        name = index == 0 ? "%argument_#{result_id}" : "%argument_#{result_id}_#{index}"
        scalar_argument(ir, values, call.argument_at(index), name, method_index)
      end
    end

    private def emit_forwarded_leaf(
      forwarded : NativeInstanceForwardedField,
      planned : ProjectNativeInstancePlannedClass,
      field_pointers : Hash(ProjectNativeInstanceField, String)?,
      caller_values : Hash(Int32, String),
      arguments : Array(String),
      method_index : Int32,
      call_operation : ProjectNativeInstanceIROperation,
      writes : Hash(Tuple(ProjectNativeInstanceIROperation, ProjectNativeInstanceIROperation), String),
      merges : Hash(NativeInstanceFieldMerge, String),
    ) : String
      # The constructor input and the scalar leaf's arguments belong to
      # different SSA scopes, even though the formals of both start at ID 1.
      values = {} of Int32 => String
      arguments.each_with_index(1) { |argument, id| values[id] = argument }
      branches = [] of NativeFieldBranch
      call_id = call_operation.result_id.not_nil!
      forward_prefix = call_id == 3 ? "forward" : "forward_call_#{call_id}"
      forwarded.leaf.operations.each do |op|
        case op.kind
        when .field_if?
          branches << emit_field_if(forwarded.leaf, op, values)
        when .field_else?
          emit_field_else(branches)
        when .field_end?
          branch = emit_field_end(branches)
          forwarded.merges_at(op).each do |merge|
            then_value = forwarded_source_value(merge.then_source, caller_values, writes, merges)
            else_value = forwarded_source_value(merge.else_source, caller_values, writes, merges)
            result = "%forward_merge_#{branch.prefix}_#{merge.field.index}"
            @lines << "  #{result} = phi i32 [ #{then_value}, %#{branch.then_predecessor.not_nil!} ], [ #{else_value}, %#{branch.else_predecessor.not_nil!} ]"
            merges[merge] = result
          end
        when .field_read?
          if origin = forwarded.selection_origin
            # Only the selected input dominates this read. Replay its own
            # checked arithmetic even when the caller discards the result.
            values[op.result_id.not_nil!] = linked_scalar_name(origin.result_id.not_nil!, forwarded.last_selection_index)
            next
          end
          source = forwarded.source_for(op)
          scalar = forwarded_source_value(source, caller_values, writes, merges)
          # All children precede their uses. Select the definition before
          # evaluating the checked leaf, reusing the setter's comparisons.
          forwarded.each_selection do |choice, index|
            high = field_input_value(choice.high, forwarded, call_id, caller_values, writes, merges)
            low = field_input_value(choice.low, forwarded, call_id, caller_values, writes, merges)
            scalar = linked_scalar_name(call_id, index)
            @lines << "  #{scalar} = select i1 #{link_condition(choice.guard)}, i32 #{high}, i32 #{low}"
          end
          values[op.result_id.not_nil!] = scalar
        when .field_write?
          field = op.field.not_nil!
          stored = value(values, op.left_id)
          if forwarded.store_required?(op)
            raise NativeInstanceEmissionError.new("InvalidVirtualStore", "virtual allocation requires a physical store") unless field_pointers
            emit_field_store(planned, field, field_pointers[field], stored)
          end
          writes[{call_operation, op}] = stored
        when .constant_int32?
          values[op.result_id.not_nil!] = op.literal.not_nil!.to_s
        when .int32_arithmetic?
          id = op.result_id.not_nil!
          result = "%#{forward_prefix}_#{id}"
          emit_arithmetic(forwarded.leaf, op.kind, op.core_binding, value(values, op.left_id), value(values, op.right_id), result, method_index)
          values[id] = result
        when .return_value?
          return value(values, op.left_id)
        else
          raise NativeInstanceEmissionError.new("UnsupportedMethodOperation", "unexpected operation in forwarded leaf")
        end
      end
      raise NativeInstanceEmissionError.new("MissingResult", "forwarded leaf has no return")
    end

    private def image_call(operation : ProjectNativeInstanceIROperation) : NativeInstanceImageCall?
      @field_schedule.try(&.image_calls[operation]?)
    end

    private def receiver_image(receiver_id : Int32) : String
      "%receiver_image_#{receiver_id}"
    end

    private def image_exit_name(call : ProjectNativeInstanceIROperation, field : ProjectNativeInstanceField) : String
      "%image_exit_#{call.result_id.not_nil!}_#{field.index}"
    end

    private def emit_image_entries(image, planned, pointer, call_id, caller_values, writes, merges) : Hash(ProjectNativeInstanceField, String)
      pointers = {} of ProjectNativeInstanceField => String
      image.entries.each do |field, source|
        stored = forwarded_source_value(source, caller_values, writes, merges)
        pointers[field] = emit_field_initialization(planned, field, pointer, stored, "image_#{call_id}")
      end
      pointers
    end

    private def linked_scalar_name(call_id, index) : String
      index.zero? ? "%linked_scalar_#{call_id}" : "%linked_scalar_#{call_id}_#{index}"
    end

    private def field_input_value(input : NativeInstanceFieldInput, forwarded, call_id, caller_values, writes, merges) : String
      if input.is_a?(Int32)
        if prior = forwarded.selection_reuse(input)
          return linked_scalar_name(prior.producer.result_id.not_nil!, prior.index)
        end
        return linked_scalar_name(call_id, input)
      end
      forwarded_source_value(input.source, caller_values, writes, merges)
    end

    private def forwarded_source_value(
      source : NativeInstanceFieldSource,
      caller_values : Hash(Int32, String),
      writes : Hash(Tuple(ProjectNativeInstanceIROperation, ProjectNativeInstanceIROperation), String)?,
      merges : Hash(NativeInstanceFieldMerge, String)?,
    ) : String
      if source.is_a?(NativeInstanceFieldMerge)
        merges.try(&.[source]?) || raise NativeInstanceEmissionError.new("MissingFieldMerge", "field merge has no dominating SSA value")
      elsif source.is_a?(NativeInstanceFieldWrite)
        writes.try(&.[{source.call, source.write}]?) || raise NativeInstanceEmissionError.new("MissingFieldWrite", "field write has no dominating SSA value")
      elsif source.is_a?(NativeInstanceFieldExit)
        image_exit_name(source.call, source.field)
      elsif source.kind.initialize_field?
        initializer_value(source, caller_values)
      else
        raise NativeInstanceEmissionError.new("InvalidFieldSource", "field source is not an initializer")
      end
    end

    private def emit_field_if(
      ir : ProjectNativeInstanceMethodIR,
      operation : ProjectNativeInstanceIROperation,
      values : Hash(Int32, String),
    ) : NativeFieldBranch
      prefix = "field_if_#{@next_field_branch}"
      @next_field_branch += 1
      emit_field_comparison(ir, operation, values, prefix, "#{prefix}_then", "#{prefix}_else")
      NativeFieldBranch.new(prefix)
    end

    # Continue in the block for the comparison result that does not jump.
    private def emit_field_comparison(ir, operation, values, prefix : String, onward : String, jump : String) : Nil
      binding = operation.core_binding
      predicate = binding.try { |bound| comparison_predicate(bound.operation) }
      unless binding && predicate && binding.authorized_for?(ir.inventory, binding.operation)
        raise NativeInstanceEmissionError.new("MissingCoreBinding", "field branch lacks authenticated Int32 comparison authority")
      end
      left = value(values, operation.left_id)
      right = operation.right_id ? value(values, operation.right_id) : "0"
      @lines << "  %#{prefix}_condition = icmp #{predicate} i32 #{left}, #{right}"
      met, other = operation.jump_if? ? {jump, onward} : {onward, jump}
      @lines << "  br i1 %#{prefix}_condition, label %#{met}, label %#{other}"
      @lines << "#{onward}:"
      @current_block = onward
    end

    private def comparison_predicate(operation : ProjectNativeCoreBindingOperation) : String?
      case operation
      when .int32_greater_than?     then "sgt"
      when .int32_greater_or_equal? then "sge"
      when .int32_less_than?        then "slt"
      when .int32_less_or_equal?    then "sle"
      when .int32_equal?            then "eq"
      when .int32_not_equal?        then "ne"
      end
    end

    private def local_slot(slot : Int32) : String
      "%local_slot_#{slot}"
    end

    private def emit_loop_start : String
      prefix = "field_loop_#{@next_field_branch}"
      @next_field_branch += 1
      @lines << "  br label %#{prefix}_head"
      @lines << "#{prefix}_head:"
      @current_block = "#{prefix}_head"
      prefix
    end

    private def emit_loop_condition(ir, operation, values, loops : Array(String)) : Nil
      prefix = loops.last? || raise NativeInstanceEmissionError.new("InvalidFieldBranch", "loop condition has no matching loop")
      emit_field_comparison(ir, operation, values, prefix, "#{prefix}_body", "#{prefix}_end")
    end

    private def emit_condition_test(ir, operation, values) : Nil
      prefix = "field_test_#{@next_field_branch}"
      @next_field_branch += 1
      emit_field_comparison(ir, operation, values, prefix, "#{prefix}_next", jump_label(operation))
    end

    # The markers up to the next label belong to a block that never runs.
    private def emit_jump(operation) : Nil
      @lines << "  br label %#{jump_label(operation)}"
      @current_block = "field_ended_#{@next_field_branch}"
      @next_field_branch += 1
      @lines << "#{@current_block}:"
    end

    # The code before the label continues there too.
    private def emit_jump_label(operation) : Nil
      label = jump_label(operation)
      @lines << "  br label %#{label}"
      @lines << "#{label}:"
      @current_block = label
    end

    private def jump_label(operation) : String
      label = operation.label || raise NativeInstanceEmissionError.new("InvalidFieldBranch", "a jump has no label")
      "field_label_#{label}"
    end

    private def emit_loop_end(loops : Array(String)) : Nil
      prefix = loops.pop? || raise NativeInstanceEmissionError.new("InvalidFieldBranch", "loop end has no matching loop")
      @lines << "  br label %#{prefix}_head"
      @lines << "#{prefix}_end:"
      @current_block = "#{prefix}_end"
    end

    private def emit_field_else(branches : Array(NativeFieldBranch)) : Nil
      branch = branches.last? || raise NativeInstanceEmissionError.new("InvalidFieldBranch", "field else has no matching if")
      raise NativeInstanceEmissionError.new("InvalidFieldBranch", "duplicate field else") if branch.then_predecessor
      branch.then_predecessor = @current_block
      @lines << "  br label %#{branch.prefix}_end"
      @lines << "#{branch.prefix}_else:"
      @current_block = "#{branch.prefix}_else"
    end

    private def emit_field_end(branches : Array(NativeFieldBranch)) : NativeFieldBranch
      branch = branches.pop? || raise NativeInstanceEmissionError.new("InvalidFieldBranch", "field end has no matching if")
      raise NativeInstanceEmissionError.new("InvalidFieldBranch", "field end has no matching else") unless branch.then_predecessor
      branch.else_predecessor = @current_block
      @lines << "  br label %#{branch.prefix}_end"
      @lines << "#{branch.prefix}_end:"
      @current_block = "#{branch.prefix}_end"
      branch
    end

    private def emit_arithmetic(
      ir : ProjectNativeInstanceMethodIR,
      kind : ProjectNativeInstanceIROperationKind,
      binding : ProjectNativeCoreBinding?,
      left : String,
      right : String,
      result : String,
      method_index : Int32,
      fits : Bool = false,
      single : Bool = false,
    ) : Nil
      raise NativeInstanceEmissionError.new("MissingCoreBinding", "integer arithmetic has no authenticated primitive binding") unless binding
      case kind
      when .checked_add_int32?
        unless binding.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32CheckedAdd)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "checked add lacks source-authenticated Int32#+ authority")
        end
        return emit_checked_arithmetic("sadd", left, right, result, "method_#{method_index}") unless fits
        # Without `nsw`: with it LLVM interleaves the inner loop of a sieve
        # and divides twice before each of its short runs.
        @lines << "  #{result} = add i32 #{left}, #{right}"
      when .wrapping_add_int32?
        unless binding.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32WrappingAdd)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "wrapping add lacks source-authenticated Int32#&+ authority")
        end
        @lines << "  #{result} = add i32 #{left}, #{right}"
      when .wrapping_subtract_int32?
        unless binding.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32WrappingSubtract)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "wrapping subtraction lacks source-authenticated Int32#&- authority")
        end
        @lines << "  #{result} = sub i32 #{left}, #{right}"
      when .checked_subtract_int32?
        unless binding.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32CheckedSubtract) ||
               binding.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32Negate)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "checked subtraction lacks source-authenticated Int32#- authority")
        end
        return emit_checked_arithmetic("ssub", left, right, result, "method_#{method_index}") unless fits
        @lines << "  #{result} = sub i32 #{left}, #{right}"
      when .checked_multiply_int32?
        unless binding.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32CheckedMultiply)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "checked multiplication lacks source-authenticated Int32#* authority")
        end
        return emit_checked_arithmetic("smul", left, right, result, "method_#{method_index}") unless fits
        @lines << "  #{result} = mul i32 #{left}, #{right}"
      when .wrapping_multiply_int32?
        unless binding.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32WrappingMultiply)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "wrapping multiplication lacks source-authenticated Int32#&* authority")
        end
        @lines << "  #{result} = mul i32 #{left}, #{right}"
      when .floor_divide_int32?, .floor_modulo_int32?
        expected = kind.floor_divide_int32? ? ProjectNativeCoreBindingOperation::Int32FloorDivide : ProjectNativeCoreBindingOperation::Int32FloorModulo
        unless binding.authorized_for?(ir.inventory, expected)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "floored division lacks source-authenticated Int32#// or Int32#% authority")
        end
        if single
          @lines << "  #{result} = #{kind.floor_divide_int32? ? "udiv" : "urem"} i32 #{left}, #{right}"
        else
          emit_floored_division(kind.floor_modulo_int32?, left, right, result, "method_#{method_index}", fits)
        end
      when .bitwise_and_int32?
        unless binding.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32BitwiseAnd)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "bitwise and lacks source-authenticated Int32#& authority")
        end
        @lines << "  #{result} = and i32 #{left}, #{right}"
      when .bitwise_or_int32?
        unless binding.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32BitwiseOr)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "bitwise or lacks source-authenticated Int32#| authority")
        end
        @lines << "  #{result} = or i32 #{left}, #{right}"
      when .bitwise_xor_int32?
        unless binding.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32BitwiseXor) ||
               binding.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32Complement)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "bitwise xor lacks source-authenticated Int32#^ or Int32#~ authority")
        end
        @lines << "  #{result} = xor i32 #{left}, #{right}"
      when .shift_left_int32?, .shift_right_int32?
        expected = kind.shift_left_int32? ? ProjectNativeCoreBindingOperation::Int32ShiftLeft : ProjectNativeCoreBindingOperation::Int32ShiftRight
        unless binding.authorized_for?(ir.inventory, expected)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "shift lacks source-authenticated Int32#<< or Int32#>> authority")
        end
        if single
          @lines << "  #{result} = #{kind.shift_left_int32? ? "shl" : "ashr"} i32 #{left}, #{right}"
        else
          emit_shift(kind.shift_left_int32?, left, right, result, "method_#{method_index}", fits)
        end
      else
        raise NativeInstanceEmissionError.new("UnsupportedMethodOperation", "expected an instance arithmetic operation")
      end
    end

    private def emit_reference_tail_method(
      ir : ProjectNativeInstanceMethodIR,
      planned : ProjectNativeInstancePlannedClass,
      method_index : Int32,
      tail : ProjectNativeInstanceReferenceTail,
    ) : Nil
      formals = ir.formals
      unless ir.method.result_type.kind.int32? && ir.method.physical_parameter_types.size == 3 &&
             formals.size == 3 && formals.map(&.value_id) == [0, 1, 2] &&
             formals[0].value_type.same_type?(ProjectNativeInstanceValueType.reference(ir.method.owner)) &&
             formals[1].value_type.kind.reference? && formals[2].value_type.kind.int32? &&
             ir.allocation.nil? && ir.operations.empty?
        raise NativeInstanceEmissionError.new("UnsupportedReferenceTailABI", "reference tail methods require receiver, reference, and Int32 formals with an Int32 result")
      end

      method_symbol = @plan.method_symbol(ir)
      @lines << "define internal i32 @#{method_symbol}(ptr %receiver, ptr %argument, i32 %counter) {"
      @lines << "entry:"
      if store = tail.store
        field = store.field
        unless field.owner.same_type?(ir.method.owner) && field.value_type.same_type?(formals[1].value_type)
          raise NativeInstanceEmissionError.new("InvalidReferenceTailStore", "reference tail store differs from the exact receiver field and argument type")
        end
        field_alignment = planned.layout.field_alignment_bytes[field.index]? ||
                          raise NativeInstanceEmissionError.new("InvalidFieldLayout", "reference tail field has no measured target alignment")
        field_pointer = "%method_#{method_index}_reference_tail_field_#{field.index}"
        @lines << "  #{field_pointer} = getelementptr inbounds %#{type_name(planned)}, ptr %receiver, i32 0, i32 #{field.index + 1}"
        @lines << "  store ptr %argument, ptr #{field_pointer}, align #{field_alignment}"
      end

      if call = tail.call
        unless call.comparison.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32GreaterThan) &&
               call.decrement.authorized_for?(ir.inventory, ProjectNativeCoreBindingOperation::Int32WrappingSubtract)
          raise NativeInstanceEmissionError.new("MissingCoreBinding", "reference tail guard and decrement lack authenticated source bindings")
        end
        condition = "%method_#{method_index}_reference_tail_positive"
        decrement = "%method_#{method_index}_reference_tail_decrement"
        result = "%method_#{method_index}_reference_tail_result"
        tail_block = "method_#{method_index}_reference_tail_recurse"
        base_block = "method_#{method_index}_reference_tail_base"
        target_symbol = @plan.method_symbol(call.target)
        @lines << "  #{condition} = icmp sgt i32 %counter, 0"
        @lines << "  br i1 #{condition}, label %#{tail_block}, label %#{base_block}"
        @lines << "#{tail_block}:"
        @lines << "  #{decrement} = sub i32 %counter, 1"
        @lines << "  #{result} = tail call i32 @#{target_symbol}(ptr %receiver, ptr %argument, i32 #{decrement})"
        @lines << "  ret i32 #{result}"
        @lines << "#{base_block}:"
        @lines << "  ret i32 #{tail.base_value}"
      else
        @lines << "  ret i32 #{tail.base_value}"
      end
      @lines << "}"
      @lines << ""
    end

    private def emit_root_registration : Nil
      count = physical_root_count
      count.times do |index|
        @lines << "  %root_slot_#{index} = getelementptr inbounds [#{count} x ptr], ptr @instance_roots, i64 0, i64 #{index}"
      end
      @lines << "  %root_table_end = getelementptr inbounds [#{count} x ptr], ptr @instance_roots, i64 0, i64 #{count}"
      @lines << "  call void @#{@plan.runtime_facts.initialize_symbol}()"
      @lines << "  call void @#{@plan.runtime_facts.root_registration_symbol}(ptr @instance_roots, ptr %root_table_end)"
    end

    private def emit_main : Nil
      @lines << "define i32 @main() {"
      @lines << "entry:"
      if ownership = @ownership
        ownership.begin_main
      else
        emit_root_registration
      end

      @program.instructions.each_with_index do |instruction, index|
        case instruction
        when ProjectNativeInstanceConstructInstruction
          emit_construction(instruction)
        when ProjectNativeInstanceAliasInstruction
          @ownership.try(&.retain(instruction.reference))
        when ProjectNativeInstanceInt32LiteralInstruction
          @main_values[instruction.result_id] = instruction.value.to_s
        when ProjectNativeInstanceInvocation
          emit_invocation(instruction)
        when ProjectNativeInstanceJoinedThreadInstruction
          emit_joined_thread(instruction)
        when ProjectNativeInstanceForeignRetentionInstruction
          emit_foreign_retention(instruction)
        when ProjectNativeInstanceCheckedAddInstruction
          left = value(@main_values, instruction.left_value_id)
          right = value(@main_values, instruction.right_value_id)
          unless instruction.binding.authorized_for?(@program.inventory, ProjectNativeCoreBindingOperation::Int32CheckedAdd)
            raise NativeInstanceEmissionError.new("MissingCoreBinding", "program addition lacks source-authenticated Int32#+ authority")
          end
          emit_checked_arithmetic("sadd", left, right, value_name(instruction.result_id), "main")
          @main_values[instruction.result_id] = value_name(instruction.result_id)
        when ProjectNativeInstancePutsInstruction
          unless instruction.binding.authorized_for?(@program.inventory, @program.core_bindings, instruction.source, instruction.argument_source)
            raise NativeInstanceEmissionError.new("UnresolvedOutput", "puts has no exact source-authorized call-site binding of one Int32 or Bool")
          end
          argument = value(@main_values, instruction.argument_value_id)
          if instruction.binding.argument_kind.bool?
            # Neither line contains a conversion, so each is its own format.
            flag = "%puts_flag_#{instruction.argument_value_id}"
            line = "%puts_line_#{instruction.argument_value_id}"
            @lines << "  #{flag} = icmp ne i32 #{argument}, 0"
            @lines << "  #{line} = select i1 #{flag}, ptr @bool_true_line, ptr @bool_false_line"
            @lines << "  call i32 (ptr, ...) @printf(ptr #{line})"
          else
            format_pointer = "%puts_format_#{instruction.argument_value_id}"
            @lines << "  #{format_pointer} = getelementptr inbounds [4 x i8], ptr @fmt_int32_line, i64 0, i64 0"
            @lines << "  call i32 (ptr, ...) @printf(ptr #{format_pointer}, i32 #{argument})"
          end
        else
          raise NativeInstanceEmissionError.new("UnsupportedProgramOperation", "source program operation is outside the native instance emitter")
        end
        # Only on the normal continuation, after all uses including join
        # or TLS deletion. Trap paths never run lifetime cleanup.
        @ownership.try(&.finish_instruction(index))
        if schedule = @field_schedule
          schedule.each_released_logical_root(index) do |original|
            if address = root_address?(original)
              @lines << "  store volatile ptr null, ptr #{address}"
            end
          end
        end
      end
      @lines << "  ret i32 0"
      @lines << "}"
    end

    private def thread_api : String
      @ownership ? "pthread" : "GC_pthread"
    end

    private def emit_thread_entry(instruction : ProjectNativeInstanceJoinedThreadInstruction) : Nil
      invocation = instruction.invocation
      method_symbol = @plan.method_symbol(invocation.method_ir)
      @lines << "define internal ptr @adamas_thread_entry(ptr %opaque_context) {"
      @lines << "entry:"
      @lines << "  %worker_context_receiver_slot = getelementptr inbounds %thread_context, ptr %opaque_context, i32 0, i32 0"
      @lines << "  %worker_receiver = load ptr, ptr %worker_context_receiver_slot, align 8"
      receiver = "%worker_receiver"
      if getter_call = instruction.getter_call
        getter_symbol = @plan.method_symbol(getter_call.method_ir)
        getter_argument = getter_call.argument.as(Int32?).try { |value| ", i32 #{value}" }
        @lines << "  %worker_getter_result = call ptr @#{getter_symbol}(ptr %worker_receiver#{getter_argument})"
        receiver = "%worker_getter_result"
      end
      @lines << "  %worker_call_result = call i32 @#{method_symbol}(ptr #{receiver}, i32 #{invocation.argument.as(Int32)})"
      @lines << "  %worker_context_result_slot = getelementptr inbounds %thread_context, ptr %opaque_context, i32 0, i32 1"
      @lines << "  store i32 %worker_call_result, ptr %worker_context_result_slot, align 4"
      @ownership.try(&.drop_capture)
      @lines << "  ret ptr null"
      @lines << "}"
      @lines << ""
    end

    private def emit_joined_thread(instruction : ProjectNativeInstanceJoinedThreadInstruction) : Nil
      binding = instruction.output_binding
      unless binding.authorized_for?(@program.inventory, @program.core_bindings, binding.source, binding.argument_source)
        raise NativeInstanceEmissionError.new("UnresolvedOutput", "joined-thread result has no exact source-authorized one-Int32 output binding")
      end

      receiver = reference_operand(instruction.capture.receiver, "%joined_thread_receiver")
      @lines << "  %joined_thread_context = alloca %thread_context, align 8"
      @lines << "  %worker_context_receiver_slot = getelementptr inbounds %thread_context, ptr %joined_thread_context, i32 0, i32 0"
      @lines << "  %worker_context_result_slot = getelementptr inbounds %thread_context, ptr %joined_thread_context, i32 0, i32 1"
      @lines << "  store ptr #{receiver}, ptr %worker_context_receiver_slot, align 8"
      @lines << "  store i32 0, ptr %worker_context_result_slot, align 4"
      @lines << "  %worker_handle = alloca ptr, align 8"
      @ownership.try(&.retain(instruction.capture.receiver))
      @lines << "  %thread_create_status = call i32 @#{thread_api}_create(ptr %worker_handle, ptr null, ptr @adamas_thread_entry, ptr %joined_thread_context)"
      @lines << "  %thread_create_failed = icmp ne i32 %thread_create_status, 0"
      @lines << "  br i1 %thread_create_failed, label %joined_thread_create_error, label %joined_thread_created"
      @lines << "joined_thread_create_error:"
      @lines << "  call void @exit(i32 1)"
      @lines << "  unreachable"
      @lines << "joined_thread_created:"
      @lines << "  %worker_handle_value = load ptr, ptr %worker_handle, align 8"
      @lines << "  %thread_join_status = call i32 @#{thread_api}_join(ptr %worker_handle_value, ptr null)"
      @lines << "  %thread_join_failed = icmp ne i32 %thread_join_status, 0"
      @lines << "  br i1 %thread_join_failed, label %joined_thread_join_error, label %joined_thread_joined"
      @lines << "joined_thread_join_error:"
      @lines << "  call void @exit(i32 1)"
      @lines << "  unreachable"
      @lines << "joined_thread_joined:"
      @lines << "  %worker_joined_result = load i32, ptr %worker_context_result_slot, align 4"
      format_pointer = "%joined_thread_puts_format"
      @lines << "  #{format_pointer} = getelementptr inbounds [4 x i8], ptr @fmt_int32_line, i64 0, i64 0"
      @lines << "  call i32 (ptr, ...) @printf(ptr #{format_pointer}, i32 %worker_joined_result)"
    end

    private def emit_foreign_retention(instruction : ProjectNativeInstanceForeignRetentionInstruction) : Nil
      borrowed = reference_operand(instruction.borrowed, "%foreign_retention_borrowed")
      @lines << "  %foreign_retention_base = call ptr @GC_base(ptr #{borrowed})"
      @lines << "  %foreign_retention_is_base = icmp eq ptr %foreign_retention_base, #{borrowed}"
      @lines << "  br i1 %foreign_retention_is_base, label %foreign_retention_base_ok, label %foreign_retention_error"
      @lines << "foreign_retention_base_ok:"
      @lines << "  %foreign_retention_key = alloca i64, align 8"
      @lines << "  store i64 0, ptr %foreign_retention_key, align 8"
      @lines << "  %foreign_retention_create_status = call i32 @pthread_key_create(ptr %foreign_retention_key, ptr null)"
      @lines << "  %foreign_retention_create_ok = icmp eq i32 %foreign_retention_create_status, 0"
      @lines << "  br i1 %foreign_retention_create_ok, label %foreign_retention_key_created, label %foreign_retention_error"
      @lines << "foreign_retention_key_created:"
      @lines << "  %foreign_retention_key_value = load i64, ptr %foreign_retention_key, align 8"
      if instruction.empty_read_at
        @lines << "  %foreign_retention_initial_value = call ptr @pthread_getspecific(i64 %foreign_retention_key_value)"
        @lines << "  %foreign_retention_initially_empty = icmp eq ptr %foreign_retention_initial_value, null"
        @lines << "  br i1 %foreign_retention_initially_empty, label %foreign_retention_key_empty, label %foreign_retention_error"
        @lines << "foreign_retention_key_empty:"
      end
      retained = reference_operand(instruction.retained, "%foreign_retention_retained")
      @lines << "  %foreign_retention_setspecific_status = call i32 @pthread_setspecific(i64 %foreign_retention_key_value, ptr #{retained})"
      @lines << "  %foreign_retention_setspecific_ok = icmp eq i32 %foreign_retention_setspecific_status, 0"
      @lines << "  br i1 %foreign_retention_setspecific_ok, label %foreign_retention_value_set, label %foreign_retention_error"
      @lines << "foreign_retention_value_set:"
      @lines << "  %foreign_retention_tls_value = call ptr @pthread_getspecific(i64 %foreign_retention_key_value)"
      @lines << "  %foreign_retention_value_matches = icmp eq ptr %foreign_retention_tls_value, #{retained}"
      @lines << "  br i1 %foreign_retention_value_matches, label %foreign_retention_value_verified, label %foreign_retention_error"
      @lines << "foreign_retention_value_verified:"
      @lines << "  %foreign_retention_delete_status = call i32 @pthread_key_delete(i64 %foreign_retention_key_value)"
      @lines << "  %foreign_retention_delete_ok = icmp eq i32 %foreign_retention_delete_status, 0"
      @lines << "  br i1 %foreign_retention_delete_ok, label %foreign_retention_complete, label %foreign_retention_error"
      @lines << "foreign_retention_error:"
      @lines << "  call void @exit(i32 1)"
      @lines << "  unreachable"
      @lines << "foreign_retention_complete:"
    end

    private def emit_invocation(instruction : ProjectNativeInstanceInvocation) : Nil
      result_id = instruction.result_id
      if reference = @forwarded_references.try { |references| references[instruction]? }
        # Snapshot the original getter result at the call site. The child root
        # remains live even if a later call overwrites the holder's field.
        @main_values[result_id] = reference_operand(reference, value_name(result_id))
        inherit_selected_root(result_id, reference)
        return
      end
      if choice = @forwarded_choices.try { |choices| choices[instruction]? }
        return if emit_forwarded_choice(result_id, choice)
      end
      receiver = reference_operand(instruction.receiver, "%receiver_#{result_id}")
      if formal = NativeInstanceOptimizationSchedule.forwarded_formal(@plan, @optimization, instruction)
        argument = instruction.argument.as(ProjectNativeInstanceReference)
        # Preserve both operand loads in their original order even when the
        # returned formal selects only one. The result may itself be an SSA
        # reference from a getter or an earlier forwarded call.
        argument_value = reference_operand(argument, "%argument_#{result_id}")
        @main_values[result_id] = formal.value_id == 0 ? receiver : argument_value
        inherit_selected_root(result_id, formal.value_id == 0 ? instruction.receiver : argument)
        return
      end
      method_symbol = @plan.method_symbol(instruction.method_ir)
      factory_site_count = @ownership.try(&.factory_site_count(result_id)) || 0
      unless factory_site_count == caller_owned_factory_site_count(instruction.method_ir)
        raise NativeInstanceEmissionError.new("InvalidFactoryResult", "factory result storage does not match the sealed allocation sites")
      end
      caller_owned_factory = factory_site_count > 0
      if instruction.method_ir.reference_tail
        counter = instruction.counter || raise NativeInstanceEmissionError.new("MissingCounter", "reference tail invocation has no exact source Int32 counter")
        argument = instruction.argument
        unless argument.is_a?(ProjectNativeInstanceReference) && instruction.method_ir.allocation.nil? &&
               instruction.method_ir.method.result_type.kind.int32?
          raise NativeInstanceEmissionError.new("UnsupportedReferenceTailCall", "reference tail invocation requires a stable reference argument and Int32 result")
        end
        if @plan.invocation_root_slot(result_id)
          raise NativeInstanceEmissionError.new("UnsupportedReferenceTailCall", "reference tail invocation cannot allocate or require an output root")
        end
        reference = reference_operand(argument, "%argument_#{result_id}")
        result = value_name(result_id)
        @lines << "  #{result} = call i32 @#{method_symbol}(ptr #{receiver}, ptr #{reference}, i32 #{counter.value})"
        @main_values[result_id] = result
        return
      end
      # The callee receives the first surviving slot, even if its first
      # source allocation was virtual. The returned object can be later.
      if !caller_owned_factory && uses_method_roots?(instruction.method_ir) && (slot = @plan.invocation_root_slot(result_id))
        if schedule = @field_schedule
          slot = schedule.invocation_root_base(@plan, instruction) ||
                 raise NativeInstanceEmissionError.new("MissingRoot", "allocating method has no physical allocation")
        end
      else
        slot = nil.as(Int32?)
      end
      arguments = String.build do |args|
        args << "ptr " << receiver
        instruction.argument_count.times do |index|
          argument = instruction.argument_at(index)
          case argument
          when Int32
            args << ", i32 " << argument
          when ProjectNativeInstanceScalarRef
            # The argument already ran in source order, including its overflow edge.
            args << ", i32 " << value(@main_values, argument.value_id)
          else
            name = index == 0 ? "%argument_#{result_id}" : "%argument_#{result_id}_#{index}"
            args << ", ptr " << reference_operand(argument, name)
          end
        end
        if caller_owned_factory
          factory_site_count.times do |site_index|
            args << ", ptr " << @ownership.not_nil!.factory_result_pointer(result_id, site_index)
          end
        elsif slot
          args << ", ptr " << root_address(slot)
        end
      end
      suffix = "call_#{result_id}"
      emit_prior_root_stores(physical_root_slot(slot), suffix) if slot && @walk_root_prefix
      result_type = method_type(instruction.method_ir.method.result_type)
      if caller_owned_factory
        if returns_caller_pointer?(instruction.method_ir, factory_site_count)
          result = value_name(result_id)
          @lines << "  #{result} = call ptr @#{method_symbol}(#{arguments})"
          @main_values[result_id] = result
        else
          @lines << "  call void @#{method_symbol}(#{arguments})"
          @main_values[result_id] = @ownership.not_nil!.factory_result_pointer(result_id)
        end
      elsif slot && instruction.method_ir.return_choice
        selected = "%selected_root_#{result_id}"
        @lines << "  #{selected} = call ptr @#{method_symbol}(#{arguments})"
        @selected_roots[result_id] = selected
        emit_branch_releases(result_id, selected)
      elsif slot && result_type == "ptr"
        @lines << "  call void @#{method_symbol}(#{arguments})"
      else
        result = value_name(result_id)
        @lines << "  #{result} = call #{result_type} @#{method_symbol}(#{arguments})"
        @main_values[result_id] = result
      end
      if slot && @walk_root_prefix
        callee = instruction.method_ir
        count = @field_schedule.try(&.physical_allocation_count(callee)) || callee.allocation_count
        count += callee.root_slot_count - callee.allocation_count
        emit_root_reloads(physical_root_slot(slot) + count, suffix)
      end
    end

    # All allocations of this call still own distinct physical slots here.
    # Compare addresses without touching object values or replaying guards.
    # An unmatched address authorizes neither a clear nor a loan.
    private def emit_branch_releases(result_id : Int32, selected : String) : Nil
      arms = @field_schedule.try(&.logical_branch_releases(result_id)) || return
      borrowers = @field_schedule.try(&.borrowed_roots(result_id))
      done = "retire_done_#{result_id}"
      unmatched = borrowers ? "retire_invalid_#{result_id}" : done
      arms.each_with_index do |(selector, slots), index|
        arm = "retire_#{result_id}_#{index}"
        miss = index + 1 == arms.size ? unmatched : "#{arm}_next"
        @lines << "  %#{arm}_matches = icmp eq ptr #{selected}, #{root_address(selector)}"
        @lines << "  br i1 %#{arm}_matches, label %#{arm}, label %#{miss}"
        @lines << "#{arm}:"
        slots.each { |slot| @lines << "  store volatile ptr null, ptr #{root_address(slot)}" }
        @lines << "  br label %#{done}"
        @lines << "#{miss}:" unless miss == unmatched
      end
      if borrowers
        @lines << "#{unmatched}:"
        @lines << "  call void @llvm.trap()"
        @lines << "  unreachable"
      end
      @lines << "#{done}:"
      return unless borrowers
      borrowers.each do |logical, donors|
        incoming = arms.keys.map_with_index do |selector, index|
          "[ #{root_address(donors[selector])}, %retire_#{result_id}_#{index} ]"
        end
        @lines << "  %borrowed_root_#{logical} = phi ptr #{incoming.join(", ")}"
      end
    end

    # A choice-returning callee returns the address of its selected root slot.
    # Compare slot addresses, then retain the target slot address so later
    # uses reload it after any collection. Validate the complete projection
    # before emitting anything, including alternatives not taken at runtime.
    private def emit_forwarded_choice(result_id : Int32, choice : ProjectNativeInstanceChoiceOrigin) : Bool
      # Stage the entire projection before publishing any instructions. A
      # missing physical slot anywhere leaves the original getter intact.
      lines = [] of String
      memo = {} of UInt64 => String
      staged = SlotValues.new
      root = project_choice_root("%choice_root_#{result_id}", choice, lines, memo, staged)
      return false unless root
      @lines.concat(lines)
      @choice_values.merge!(staged)
      @selected_roots[result_id] = root
      result = value_name(result_id)
      @lines << "  #{result} = load volatile ptr, ptr #{root}"
      @main_values[result_id] = result
      true
    end

    private def known_slot_expression(staged : SlotValues, expression : SlotExpression) : SlotDefinition?
      @choice_values[expression]? || staged[expression]?
    end

    private def emit_slot_expression(
      lines : Array(String),
      staged : SlotValues,
      expression : SlotExpression,
      name : String,
    ) : String
      if existing = known_slot_expression(staged, expression)
        return existing.name
      end
      lines << "  #{name} = #{expression.llvm}"
      staged[expression] = SlotDefinition.new(name, @choice_values.size + staged.size)
      name
    end

    # Walk exactly the same predicate for lookup and emission. A lookup
    # miss must not leave a partial comparison or disjunction in the IR.
    private def slot_group_condition(selected, arms, &) : String?
      condition = nil
      arms.each do |ordinal, key, _|
        comparison = yield SlotComparison.new(selected, key), ordinal
        return unless comparison
        if previous = condition
          condition = yield SlotDisjunction.new(previous, comparison), ordinal
          return unless condition
        else
          condition = comparison
        end
      end
      condition
    end

    private def known_slot_selection(selected, arms, on_true, on_false, staged) : SlotDefinition?
      condition = slot_group_condition(selected, arms) do |expression, _|
        known_slot_expression(staged, expression).try(&.name)
      end
      return unless condition
      known_slot_expression(staged, SlotSelection.new(condition, on_true, on_false))
    end

    private def project_choice_root(
      prefix : String,
      choice : ProjectNativeInstanceChoiceOrigin,
      lines : Array(String),
      memo : Hash(UInt64, String),
      staged : SlotValues,
    ) : String?
      # The schedule bounds all paths. Reuse a shared child's slot expression.
      memo_key = choice.targets.object_id
      return memo[memo_key] if memo.has_key?(memo_key)
      producer = choice.producer
      selected = @selected_roots[producer.result_id]?
      first = @plan.invocation_root_slot(producer.result_id)
      return unless selected && first && !choice.targets.empty?
      alternatives = [] of Tuple(Int32, String, String)
      choice.targets.each do |ordinal, target|
        key_slot = root_address?(first + ordinal)
        return unless key_slot
        target_root = case target
                      when ProjectNativeInstanceChoiceOrigin
                        project_choice_root("#{prefix}_arm_#{ordinal}", target, lines, memo, staged)
                      when Int32
                        root_address?(first + target)
                      when ProjectNativeInstanceRootRef
                        root_address?(@plan.construction_root_slot(target.slot))
                      when ProjectNativeInstanceResultRef
                        original = @plan.invocation_result_root_slot(target.value_id)
                        original.try { |slot| root_address?(slot) }
                      end
        return unless target_root
        alternatives << {ordinal, key_slot, target_root}
      end
      if alternatives.all? { |entry| entry[1] == entry[2] }
        root = selected
      elsif alternatives.all? { |entry| entry[2] == alternatives.first[2] }
        root = alternatives.first[2]
      else
        # Exactly one key matches. Use the largest group as the default,
        # keeping the old last-arm default when all targets are distinct.
        # Group by the resolved slot expression, never by an object load.
        groups = alternatives.reverse_each.group_by(&.[2])
        default, fallback = groups.max_by { |_, arms| arms.size }
        root = default
        groups.each do |target, arms|
          next if target == default
          # Only the innermost pair remains when every outer group misses.
          # On that domain the default predicate is the exact inverse. Never
          # publish this masked equivalence as an unconditional expression.
          if root == default && (inverse = known_slot_selection(selected, fallback, default, target, staged))
            # Keep the first representative even if the other orientation
            # becomes available later. Outer selections key on its SSA name.
            direct = known_slot_selection(selected, arms, target, default, staged)
            root = direct && direct.order < inverse.order ? direct.name : inverse.name
            next
          end
          condition = slot_group_condition(selected, arms) do |expression, ordinal|
            op = expression.is_a?(SlotComparison) ? "cmp" : "or"
            emit_slot_expression(lines, staged, expression, "#{prefix}_#{op}_#{ordinal}")
          end
          selection = SlotSelection.new(condition.not_nil!, target, root)
          root = emit_slot_expression(lines, staged, selection, "#{prefix}_select_#{arms.first[0]}")
        end
      end
      memo[memo_key] = root
    end

    private def projected_slot?(original : Int32) : Int32?
      if schedule = @field_schedule
        schedule.projected_root_slot(original)
      elsif original >= 0 && original < @plan.root_slot_count
        original
      end
    end

    private def root_address?(original : Int32) : String?
      return "%borrowed_root_#{original}" if @field_schedule.try(&.borrowed_root?(original))
      projected_slot?(original).try { |slot| "%root_slot_#{slot}" }
    end

    private def root_address(original : Int32) : String
      root_address?(original) || raise NativeInstanceEmissionError.new("MissingRoot", "live instance has no physical root address")
    end

    private def inherit_selected_root(result_id : Int32, reference : ProjectNativeInstanceReference) : Nil
      if reference.is_a?(ProjectNativeInstanceResultRef)
        if root = @selected_roots[reference.value_id]?
          @selected_roots[result_id] = root
        end
      end
    end

    private def reference_operand(reference : ProjectNativeInstanceReference, name : String) : String
      if ownership = @ownership
        return value(@main_values, reference.value_id) if reference.is_a?(ProjectNativeInstanceResultRef)
        return ownership.pointer(reference.as(ProjectNativeInstanceRootRef).slot)
      end
      if reference.is_a?(ProjectNativeInstanceResultRef)
        if root = @selected_roots[reference.value_id]?
          @lines << "  #{name} = load volatile ptr, ptr #{root}"
          return name
        end
      end
      original = case reference
                 when ProjectNativeInstanceRootRef
                   @plan.construction_root_slot(reference.slot)
                 when ProjectNativeInstanceResultRef
                   @plan.invocation_result_root_slot(reference.value_id) || return value(@main_values, reference.value_id)
                 else
                   raise NativeInstanceEmissionError.new("UnsupportedReferenceOperand", "instance reference operand has no LLVM carrier")
                 end
      @lines << "  #{name} = load volatile ptr, ptr #{root_address(original)}"
      name
    end

    # An array lives inside the object. It has no value carrier. A Bool field
    # takes one byte there, as in Crystal.
    private def field_carrier(type : ProjectNativeInstanceValueType) : String
      return "i1" if type.kind.bool?
      type.kind.int32_array? ? "[#{type.array_length} x i32]" : llvm_type(type)
    end

    # Outside a field, a Bool is the Int32 1 or 0.
    private def method_type(type : ProjectNativeInstanceValueType) : String
      type.kind.bool? ? "i32" : llvm_type(type)
    end

    private def llvm_type(type : ProjectNativeInstanceValueType) : String
      case type.kind
      when .int32?
        "i32"
      when .reference?
        "ptr"
      else
        raise NativeInstanceEmissionError.new("UnsupportedMethodABI", "method parameter or result type has no LLVM carrier")
      end
    end

    private def emit_construction(instruction : ProjectNativeInstanceConstructInstruction) : Nil
      logical_id = instruction.logical_object_id
      planned = @plan.class_for(instruction.klass.type_key)
      suffix = logical_id.to_s
      if ownership = @ownership
        raw = ownership.allocate(logical_id, planned.layout.size_bytes) { |base| emit_null_check(base, suffix) }
        ownership.retain_fields(logical_id)
      else
        raw = "%allocated_#{suffix}"
        original = @plan.construction_root_slot(logical_id)
        address = root_address(original)
        emit_prior_root_stores(physical_root_slot(original), suffix) if @walk_root_prefix
        emit_allocation(planned.layout, raw, suffix)
        @lines << "  store volatile ptr #{raw}, ptr #{address}"
        emit_root_reloads(physical_root_slot(original) + 1, suffix) if @walk_root_prefix
      end
      initial_values = instruction.initial_values
      operands = initial_values.map_with_index do |argument, index|
        if argument.is_a?(ProjectNativeInstanceRootRef)
          name = "%constructor_argument_#{suffix}"
          name += "_#{index}" if initial_values.size > 1
          reference_operand(argument, name)
        else
          argument.to_s
        end
      end
      emit_object_header(planned, raw, suffix)
      instruction.initializer.field_writes.each do |write|
        if write.zero_fill?
          emit_zero_fill(planned, write.field, raw, suffix)
          next
        end
        # Formal zero is the newly allocated receiver. Other formals are
        # source arguments, whose positions need not match field writes.
        initial_value = if write.value_id == 0
                          raw
                        else
                          operands[write.value_id - 1]? || raise NativeInstanceEmissionError.new("MissingOperand", "initializer has no matching constructor argument")
                        end
        emit_field_initialization(planned, write.field, raw, initial_value, suffix)
      end
    end

    # Only the exclusive end varies by site. Keep the loop out of main
    # even when LLVM knows the exact prefix length at every call.
    private def emit_root_walk(*, republish : Bool) : Nil
      name = republish ? "instance_republish_roots" : "instance_reload_roots"
      @lines << "define internal void @#{name}(i64 %count) noinline {"
      @lines << "entry:"
      @lines << "  br label %test"
      @lines << "test:"
      @lines << "  %index = phi i64 [ 0, %entry ], [ %next, %visit ]"
      @lines << "  %more = icmp ult i64 %index, %count"
      @lines << "  br i1 %more, label %visit, label %done"
      @lines << "visit:"
      @lines << "  %slot = getelementptr inbounds ptr, ptr @instance_roots, i64 %index"
      @lines << "  %root = load volatile ptr, ptr %slot"
      @lines << "  store volatile ptr %root, ptr %slot" if republish
      @lines << "  %next = add i64 %index, 1"
      @lines << "  br label %test"
      @lines << "done:"
      @lines << "  ret void"
      @lines << "}"
      @lines << ""
    end

    private def emit_prior_root_stores(count : Int32, suffix : String) : Nil
      if count > INLINE_ROOT_LIMIT
        @lines << "  call void @instance_republish_roots(i64 #{count})"
        return
      end
      count.times do |slot|
        prior_value = "%pre_root_#{suffix}_#{slot}"
        @lines << "  #{prior_value} = load volatile ptr, ptr %root_slot_#{slot}"
        @lines << "  store volatile ptr #{prior_value}, ptr %root_slot_#{slot}"
      end
    end

    # The result and every object that it can refer to live in the frame of
    # the calling Int32 method, also those of factories that it calls.
    private def emit_factory_storage(operation : ProjectNativeInstanceIROperation) : Nil
      return unless call = operation.factory_call
      result_id = operation.result_id.not_nil!
      factory_sites(emitted_method(call.target)).each_with_index do |klass, site_index|
        storage = @ownership.not_nil!.factory_result_pointer(result_id, site_index)
        @lines << "  #{storage} = alloca i8, i64 #{@plan.class_for(klass.type_key).layout.size_bytes}, align 8"
      end
    end

    # The classes of a factory's persistent slots in their order: its own
    # objects, then those of each factory call.
    private def factory_sites(ir : ProjectNativeInstanceMethodIR) : Array(ProjectNativeInstanceClass)
      sites = [] of ProjectNativeInstanceClass
      ir.each_allocation { |_, klass| sites << klass }
      ir.operations.each { |op| op.factory_call.try { |call| sites.concat(factory_sites(emitted_method(call.target))) } }
      sites
    end

    # The callee uses the same calling convention as for main. On the heap no
    # later call reuses the roots that the callee leaves live.
    private def emit_factory_call(
      ir : ProjectNativeInstanceMethodIR,
      call : ProjectNativeInstanceIRFactoryCall,
      result_id : Int32,
      receiver : String,
      values : Hash(Int32, String),
      root_offset : Int32,
      method_index : Int32,
    ) : String
      callee = emitted_method(call.target)
      symbol = @plan.method_symbol(callee)
      result = value_name(result_id)
      arguments = String.build do |args|
        args << "ptr " << receiver
        callee.method.parameters.each_with_index do |parameter, index|
          argument = call[index]
          passed = if scalar = argument.scalar
                     scalar_argument(ir, values, scalar, "%argument_#{result_id}_#{index}", method_index)
                   else
                     value(values, argument.reference_id)
                   end
          args << ", " << llvm_type(parameter.value_type) << ' ' << passed
        end
      end
      count = caller_owned_factory_site_count(callee)
      if count > 0
        # A factory passes on a part of the storage that its caller provides.
        passes_storage = caller_owned_factory_site_count(ir) > 0
        raise NativeInstanceEmissionError.new("InvalidFactoryResult", "factory call has no caller storage") unless passes_storage || @all_methods_on_stack
        storage = Array(String).new(count) do |site_index|
          passes_storage ? factory_result_storage_argument(root_offset + site_index) : @ownership.not_nil!.factory_result_pointer(result_id, site_index)
        end
        arguments += storage.join { |pointer| ", ptr #{pointer}" }
        if returns_caller_pointer?(callee, count)
          @lines << "  #{result} = call ptr @#{symbol}(#{arguments})"
          return result
        end
        @lines << "  call void @#{symbol}(#{arguments})"
        return storage.first
      end
      raise NativeInstanceEmissionError.new("MissingRoot", "nested factory call has no caller roots") unless uses_method_roots?(ir)
      root = "%factory_root_#{result_id}"
      selected = "%selected_root_#{result_id}"
      @lines << "  #{root} = getelementptr inbounds ptr, ptr %result_root, i64 #{root_offset}"
      if index = callee.returned_allocation_index
        @lines << "  call void @#{symbol}(#{arguments}, ptr #{root})"
        # The callee gives consecutive roots to its physical objects only.
        ordinal = callee.allocations.first(index).count { |site| !virtual_allocation?(callee, site.result_id.not_nil!) }
        @lines << "  #{selected} = getelementptr inbounds ptr, ptr #{root}, i64 #{ordinal}"
      else
        @lines << "  #{selected} = call ptr @#{symbol}(#{arguments}, ptr #{root})"
      end
      @lines << "  #{result} = load volatile ptr, ptr #{selected}"
      result
    end

    private def emitted_method(ir : ProjectNativeInstanceMethodIR) : ProjectNativeInstanceMethodIR
      @program.method_ir_at(@program.method_index?(ir.method).not_nil!)
    end

    private def factory_result_storage_argument(site_index : Int32) : String
      raise NativeInstanceEmissionError.new("InvalidFactoryResult", "factory result site index must be nonnegative") if site_index < 0
      site_index == 0 ? "%result_storage" : "%result_storage_#{site_index}"
    end

    # The frame proof admits all allocating reference methods together.
    # Check each call against this signature without rescanning main.
    private def caller_owned_factory_site_count(ir : ProjectNativeInstanceMethodIR) : Int32
      return 0 unless @ownership.try(&.factories?) && ir.method.result_type.kind.reference?
      ir.shared_root_offset
    end

    private def returns_caller_pointer?(ir : ProjectNativeInstanceMethodIR, count : Int32) : Bool
      count > 1 || (count == 1 && !ir.return_choice.nil?)
    end

    private def stack_method?(ir : ProjectNativeInstanceMethodIR) : Bool
      @all_methods_on_stack || @contract_frames.has_key?(ir.method)
    end

    # The internal root parameter must agree at the declaration and every call.
    private def uses_method_roots?(ir : ProjectNativeInstanceMethodIR) : Bool
      !stack_method?(ir) && !@field_schedule.try(&.virtualized?(ir))
    end

    private def virtual_allocation?(ir : ProjectNativeInstanceMethodIR, id : Int32) : Bool
      @field_schedule.try(&.virtual_allocation?(ir, id)) || false
    end

    private def physical_root_count : Int32
      @field_schedule.try(&.physical_root_count) || @plan.root_slot_count
    end

    private def physical_root_slot(original : Int32) : Int32
      @field_schedule.try(&.physical_root_slot(original)) || original
    end

    private def emit_root_reloads(count : Int32, suffix : String) : Nil
      if count > INLINE_ROOT_LIMIT
        @lines << "  call void @instance_reload_roots(i64 #{count})"
        return
      end
      count.times do |slot|
        @lines << "  %post_root_#{suffix}_#{slot} = load volatile ptr, ptr %root_slot_#{slot}"
      end
    end

    private def emit_allocation(layout : ProjectNativeInstanceLayout, raw : String, suffix : String) : Nil
      @lines << "  #{raw} = call ptr @#{@plan.runtime_facts.scanned_allocation_symbol}(i64 #{layout.size_bytes})"
      emit_null_check(raw, suffix)
    end

    private def emit_null_check(raw : String, suffix : String) : Nil
      failed = "allocation_failed_#{suffix}"
      ready = "allocation_ready_#{suffix}"
      is_null = "%allocation_is_null_#{suffix}"
      @lines << "  #{is_null} = icmp eq ptr #{raw}, null"
      @lines << "  br i1 #{is_null}, label %#{failed}, label %#{ready}"
      @lines << "#{failed}:"
      @lines << "  call void @llvm.trap()"
      @lines << "  unreachable"
      @lines << "#{ready}:"
    end

    private def emit_object_header(planned : ProjectNativeInstancePlannedClass, raw : String, suffix : String) : Nil
      header_pointer = "%header_#{suffix}"
      @lines << "  #{header_pointer} = getelementptr inbounds %#{type_name(planned)}, ptr #{raw}, i32 0, i32 0"
      @lines << "  store i32 #{planned.class_id}, ptr #{header_pointer}, align #{planned.layout.header_alignment_bytes}"
    end

    private def emit_field_initialization(
      planned : ProjectNativeInstancePlannedClass,
      field : ProjectNativeInstanceField,
      raw : String,
      initial_value : String,
      suffix : String,
    ) : String
      field_pointer = "%constructor_field_#{suffix}_#{field.index}"
      @lines << "  #{field_pointer} = getelementptr inbounds %#{type_name(planned)}, ptr #{raw}, i32 0, i32 #{field.index + 1}"
      emit_field_store(planned, field, field_pointer, initial_value)
      field_pointer
    end

    private def emit_zero_fill(planned : ProjectNativeInstancePlannedClass, field : ProjectNativeInstanceField, raw : String, suffix : String) : Nil
      size = planned.layout.field_size_bytes[field.index]?
      alignment = planned.layout.field_alignment_bytes[field.index]?
      unless size && alignment && field.value_type.kind.int32_array? && size == field.value_type.array_length.to_u64 * 4
        raise NativeInstanceEmissionError.new("InvalidFieldLayout", "array field has no exact target layout")
      end
      field_pointer = "%constructor_field_#{suffix}_#{field.index}"
      @lines << "  #{field_pointer} = getelementptr inbounds %#{type_name(planned)}, ptr #{raw}, i32 0, i32 #{field.index + 1}"
      @lines << "  call void @llvm.memset.p0.i64(ptr align #{alignment} #{field_pointer}, i8 0, i64 #{size}, i1 false)"
    end

    # In Crystal source a negative index counts from the end, as in
    # Indexable#[]. Only an access that follows an equal one has no check.
    private def emit_array_element(
      ir : ProjectNativeInstanceMethodIR,
      operation : ProjectNativeInstanceIROperation,
      planned : ProjectNativeInstancePlannedClass,
      values : Hash(Int32, String),
      method_index : Int32,
      field_pointers : Hash(ProjectNativeInstanceField, String),
      checked_positions : Hash(ProjectNativeInstanceIROperation, String),
      earlier : ProjectNativeInstanceIROperation?,
    ) : String
      expected = operation.kind.array_read? ? ProjectNativeCoreBindingOperation::Int32ArrayRead : ProjectNativeCoreBindingOperation::Int32ArrayWrite
      unless operation.core_binding.try(&.authorized_for?(ir.inventory, expected))
        raise NativeInstanceEmissionError.new("InvalidArrayAccess", "array access has no pinned Crystal binding")
      end
      field = operation.field || raise NativeInstanceEmissionError.new("InvalidArrayAccess", "array access has no field")
      length = field.value_type.array_length
      raise NativeInstanceEmissionError.new("InvalidArrayAccess", "array access needs an Int32 array field") unless field.value_type.kind.int32_array? && length > 0
      pointer = receiver_field_pointer(operation, planned, method_index, field_pointers)
      index = value(values, operation.left_id)
      scope = "method_#{method_index}_index_#{@next_check}"
      @next_check += 1
      if earlier
        offset = checked_positions[earlier]? || raise NativeInstanceEmissionError.new("InvalidArrayAccess", "array access follows no checked access")
        @lines << "  %#{scope}_element = getelementptr inbounds [#{length} x i32], ptr #{pointer}, i64 0, i64 #{offset}"
        return "%#{scope}_element"
      end
      # Only an index outside the array takes the second test. A select would
      # delay every element address by the adjustment of negative indices.
      from_end = ir.negative_index?
      @lines << "  %#{scope}_inside = icmp ult i32 #{index}, #{length}"
      @lines << "  br i1 %#{scope}_inside, label %#{scope}_ok, label %#{scope}_#{from_end ? "outside" : "fail"}, !prof !0"
      if from_end
        @lines << "#{scope}_outside:"
        @lines << "  %#{scope}_from_end = add i32 #{index}, #{length}"
        @lines << "  %#{scope}_negative = icmp ult i32 %#{scope}_from_end, #{length}"
        @lines << "  br i1 %#{scope}_negative, label %#{scope}_ok, label %#{scope}_fail"
      end
      @lines << "#{scope}_fail:"
      @lines << "  call void @llvm.trap()"
      @lines << "  unreachable"
      @lines << "#{scope}_ok:"
      if from_end
        @lines << "  %#{scope}_position = phi i32 [ #{index}, %#{@current_block} ], [ %#{scope}_from_end, %#{scope}_outside ]"
        index = "%#{scope}_position"
      end
      @current_block = "#{scope}_ok"
      @lines << "  %#{scope}_offset = zext i32 #{index} to i64"
      checked_positions[operation] = "%#{scope}_offset"
      @lines << "  %#{scope}_element = getelementptr inbounds [#{length} x i32], ptr #{pointer}, i64 0, i64 %#{scope}_offset"
      "%#{scope}_element"
    end

    private def emit_field_store(planned : ProjectNativeInstancePlannedClass, field : ProjectNativeInstanceField, pointer : String, stored : String) : Nil
      alignment = planned.layout.field_alignment_bytes[field.index]? ||
                  raise NativeInstanceEmissionError.new("InvalidFieldLayout", "field store has no target alignment")
      if field.value_type.kind.bool?
        narrow = "%field_bool_#{@next_bool_store}"
        @next_bool_store += 1
        @lines << "  #{narrow} = trunc i32 #{stored} to i1"
        stored = narrow
      end
      @lines << "  store #{field_carrier(field.value_type)} #{stored}, ptr #{pointer}, align #{alignment}"
    end

    private def emit_field_load(planned : ProjectNativeInstancePlannedClass, field : ProjectNativeInstanceField, pointer : String, result : String) : Nil
      alignment = planned.layout.field_alignment_bytes[field.index]? ||
                  raise NativeInstanceEmissionError.new("InvalidFieldLayout", "field layout has no alignment entry")
      loaded = field.value_type.kind.bool? ? "#{result}_field" : result
      @lines << "  #{loaded} = load #{field_carrier(field.value_type)}, ptr #{pointer}, align #{alignment}"
      @lines << "  #{result} = zext i1 #{loaded} to i32" if field.value_type.kind.bool?
    end

    private def emit_checked_arithmetic(intrinsic : String, left : String, right : String, result : String, scope : String) : Nil
      pair = "%#{scope}_checked_pair_#{@next_check}"
      overflow = "%#{scope}_overflow_#{@next_check}"
      failure = "#{scope}_overflow_fail_#{@next_check}"
      continuation = "#{scope}_overflow_ok_#{@next_check}"
      @next_check += 1
      @lines << "  #{pair} = call { i32, i1 } @llvm.#{intrinsic}.with.overflow.i32(i32 #{left}, i32 #{right})"
      @lines << "  #{result} = extractvalue { i32, i1 } #{pair}, 0"
      @lines << "  #{overflow} = extractvalue { i32, i1 } #{pair}, 1"
      @lines << "  br i1 #{overflow}, label %#{failure}, label %#{continuation}"
      @lines << "#{failure}:"
      @lines << "  call void @llvm.trap()"
      @lines << "  unreachable"
      @lines << "#{continuation}:"
      @current_block = continuation
    end

    # The LLVM instructions round toward zero. An inexact result with operands
    # of different signs moves to the floor. A zero divisor and MIN // -1 trap,
    # but MIN % -1 is 0, and LLVM leaves both divisions of MIN by -1 undefined.
    private def emit_floored_division(modulo : Bool, left : String, right : String, result : String, scope : String, fits : Bool) : Nil
      prefix = "#{scope}_division_#{@next_check}"
      @next_check += 1
      divisor = right
      unless fits
        @lines << "  %#{prefix}_zero = icmp eq i32 #{right}, 0"
        @lines << "  %#{prefix}_minus_one = icmp eq i32 #{right}, -1"
        if modulo
          failed = "%#{prefix}_zero"
        else
          failed = "%#{prefix}_failed"
          @lines << "  %#{prefix}_lowest = icmp eq i32 #{left}, #{Int32::MIN}"
          @lines << "  %#{prefix}_overflow = and i1 %#{prefix}_lowest, %#{prefix}_minus_one"
          @lines << "  #{failed} = or i1 %#{prefix}_zero, %#{prefix}_overflow"
        end
        @lines << "  br i1 #{failed}, label %#{prefix}_fail, label %#{prefix}_ok"
        @lines << "#{prefix}_fail:"
        @lines << "  call void @llvm.trap()"
        @lines << "  unreachable"
        @lines << "#{prefix}_ok:"
        @current_block = "#{prefix}_ok"
        if modulo
          divisor = "%#{prefix}_divisor"
          @lines << "  #{divisor} = select i1 %#{prefix}_minus_one, i32 1, i32 #{right}"
        end
      end
      @lines << "  %#{prefix}_remainder = srem i32 #{left}, #{divisor}"
      @lines << "  %#{prefix}_signs = xor i32 %#{prefix}_remainder, #{right}"
      @lines << "  %#{prefix}_opposite = icmp slt i32 %#{prefix}_signs, 0"
      @lines << "  %#{prefix}_inexact = icmp ne i32 %#{prefix}_remainder, 0"
      @lines << "  %#{prefix}_moved = and i1 %#{prefix}_opposite, %#{prefix}_inexact"
      if modulo
        @lines << "  %#{prefix}_floored = add i32 %#{prefix}_remainder, #{right}"
        @lines << "  #{result} = select i1 %#{prefix}_moved, i32 %#{prefix}_floored, i32 %#{prefix}_remainder"
      else
        @lines << "  %#{prefix}_quotient = sdiv i32 #{left}, #{right}"
        @lines << "  %#{prefix}_one = zext i1 %#{prefix}_moved to i32"
        @lines << "  #{result} = sub i32 %#{prefix}_quotient, %#{prefix}_one"
      end
    end

    # Follows Int#<< and Int#>>: a negative count shifts by its absolute value
    # in the other direction, and a count above 31 gives 0. The smallest Int32
    # has no absolute value, so it traps.
    private def emit_shift(to_left : Bool, left : String, right : String, result : String, scope : String, fits : Bool) : Nil
      prefix = "#{scope}_shift_#{@next_check}"
      @next_check += 1
      unless fits
        @lines << "  %#{prefix}_lowest = icmp eq i32 #{right}, #{Int32::MIN}"
        @lines << "  br i1 %#{prefix}_lowest, label %#{prefix}_fail, label %#{prefix}_ok"
        @lines << "#{prefix}_fail:"
        @lines << "  call void @llvm.trap()"
        @lines << "  unreachable"
        @lines << "#{prefix}_ok:"
        @current_block = "#{prefix}_ok"
      end
      @lines << "  %#{prefix}_reverse = icmp slt i32 #{right}, 0"
      @lines << "  %#{prefix}_opposite = sub i32 0, #{right}"
      @lines << "  %#{prefix}_count = select i1 %#{prefix}_reverse, i32 %#{prefix}_opposite, i32 #{right}"
      @lines << "  %#{prefix}_short = icmp ult i32 %#{prefix}_count, 32"
      # LLVM gives no value to a shift by 32 or more.
      @lines << "  %#{prefix}_masked = and i32 %#{prefix}_count, 31"
      @lines << "  %#{prefix}_left = shl i32 #{left}, %#{prefix}_masked"
      @lines << "  %#{prefix}_right = ashr i32 #{left}, %#{prefix}_masked"
      arms = {"%#{prefix}_left", "%#{prefix}_right"}
      forward, backward = to_left ? arms : arms.reverse
      @lines << "  %#{prefix}_moved = select i1 %#{prefix}_reverse, i32 #{backward}, i32 #{forward}"
      @lines << "  #{result} = select i1 %#{prefix}_short, i32 %#{prefix}_moved, i32 0"
    end

    private def type_name(planned : ProjectNativeInstancePlannedClass) : String
      "instance_class_#{planned.class_id}"
    end

    private def value_name(id : Int32) : String
      raise NativeInstanceEmissionError.new("InvalidValueID", "native instance SSA IDs must be nonnegative") if id < 0
      "%value_#{id}"
    end

    private def value(values : Hash(Int32, String), id : Int32?) : String
      index = id || raise NativeInstanceEmissionError.new("MissingOperand", "native instance operation has a missing operand")
      raise NativeInstanceEmissionError.new("InvalidValueID", "native instance SSA IDs must be nonnegative") if index < 0
      values[index]? || raise NativeInstanceEmissionError.new("UndefinedOperand", "native instance operation uses an undefined SSA value")
    end
  end
end
