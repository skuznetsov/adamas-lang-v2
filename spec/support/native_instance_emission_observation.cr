require "../../src/adamas_v2"

module AdamasV2
  module SpecSupport
    class NativeInstanceReceiverReport
      record Receiver,
        origin : ProjectNativeInstanceReferenceOrigin,
        call_source : ProjectHirNodeHandle,
        method_declaration : ProjectHirNodeHandle do
        def receiver_object_id : Int32?
          origin.allocation.try(&.logical_object_id)
        end
      end

      getter receivers : Array(Receiver)
      getter escape_by_allocation : Hash(Int32, Symbol)
      getter method_placements : Array(ProjectNativeInstancePlacementAssessment)
      getter instance_plan : ProjectNativeInstanceEmissionPlan
      getter method_taints : Array(ProjectNativeInstanceTaintSummary)
      getter method_retentions : Array(ProjectNativeInstanceRetentionSummary)
      getter field_retentions : Array(Array(ProjectNativeInstanceRetentionFact))
      getter thread_publications : Array(ProjectNativeInstancePublicationFact)
      getter thread_escapes : Array(ProjectNativeInstanceThreadEscapeFact)
      getter foreign_effects : Array(ProjectNativeInstanceForeignEffects)
      getter foreign_escapes : Array(ProjectNativeInstanceForeignEscapeFact)
      getter program : ProjectNativeInstanceProgram
      getter source_snapshot : ProjectHirSourceSnapshot
      getter source_units : Array(SourceUnitKey)
      getter manifest_sha256 : String

      def initialize(@instance_plan : ProjectNativeInstanceEmissionPlan)
        plan = @instance_plan
        @program = plan.program
        @source_snapshot = @program.inventory.bridge.hir_snapshot
        @source_units = @program.require_order
        @manifest_sha256 = plan.runtime_facts.manifest_sha256
        flow = ProjectNativeInstanceReferenceFlow.new(@program)
        invocations = @program.invocations
        @receivers = invocations.map do |invocation|
          origin = flow.origin_of_receiver(invocation, max_transfers: invocations.size)
          Receiver.new(origin, invocation.source, invocation.method_ir.method.declaration)
        end
        allocations = @program.reference_allocations
        @field_retentions = allocations.map do |allocation|
          flow.field_retentions(allocation, max_operations: 1)
        end
        @thread_publications = allocations.map do |allocation|
          flow.thread_publication(allocation, max_operations: 1 + invocations.size)
        end
        @thread_escapes = [] of ProjectNativeInstanceThreadEscapeFact
        if @program.joined_thread
          thread_closure = ProjectNativeInstanceEscapeAnalysis.thread_publication(@program, max_operations: allocations.size + invocations.size)
          @thread_escapes = allocations.map { |allocation| thread_closure.query(allocation) }
        end
        @foreign_effects = @program.constructions.map do |allocation|
          flow.foreign_effects(allocation, max_operations: 1)
        end
        @foreign_escapes = [] of ProjectNativeInstanceForeignEscapeFact
        if @program.foreign_retention
          closure = ProjectNativeInstanceEscapeAnalysis.foreign_retention(@program, max_operations: allocations.size)
          @foreign_escapes = allocations.map { |allocation| closure.query(allocation) }
        end
        @escape_by_allocation = @program.constructions.to_h do |allocation|
          {allocation.logical_object_id, :unknown}
        end
        @method_placements = ProjectNativeInstancePlacementAnalysis.query(plan, max_escape_operations: 7, max_field_operations: 7)
        @method_taints = plan.method_irs.map do |ir|
          ProjectNativeInstanceTaintAnalysis.query(ir, max_operations: 7)
        end
        methods = plan.method_irs
        @method_retentions = methods.compact_map do |ir|
          ProjectNativeInstanceRetentionAnalysis.query(@program, ir, max_methods: methods.size) if ir.reference_tail
        end
      end
    end

    class NativeInstanceEmissionObservation
      METADATA = "!adamas_handoff_probe = !{!9999}\n!9999 = !{i32 1}\n"

      @@active : self? = nil

      getter report : NativeInstanceReceiverReport? = nil
      getter assembler_input : String? = nil

      getter link_object : String?
      getter inspect_bitcode : Proc(String, Nil)?

      def initialize(
        @report_enabled : Bool,
        @add_metadata : Bool,
        @transform_ir : Proc(String, String)? = nil,
        @link_object : String? = nil,
        @inspect_bitcode : Proc(String, Nil)? = nil,
      )
      end

      def self.active : self?
        @@active
      end

      def capture(&)
        prior = @@active
        @@active = self
        yield
      ensure
        @@active = prior
      end

      def read_plan(plan : ProjectNativeInstanceEmissionPlan) : Nil
        @report = NativeInstanceReceiverReport.new(plan) if @report_enabled
      end

      def before_assembly(path : String) : Nil
        ir = File.read(path)
        transform = @transform_ir
        ir = transform.call(ir) if transform
        ir += METADATA if @add_metadata
        File.write(path, ir) if transform || @add_metadata
        @assembler_input = ir
      end
    end
  end

  class NativeInstanceRuntimeFacts
    def with_allocation_effects_for_spec(effects : NativeInstanceAllocationEffect) : self
      copy = dup
      copy.allocation_effects_for_spec = effects
      copy
    end

    protected def allocation_effects_for_spec=(effects : NativeInstanceAllocationEffect) : Nil
      @allocation_effects = effects
    end
  end

  class ProjectNativeInstanceMethodIR
    def with_forged_constructor_argument_for_spec : ProjectNativeInstanceMethodIR
      operations = @operations.dup
      initializer = field_initialization.not_nil!.initializer.not_nil!
      operations[1] = ProjectNativeInstanceIROperation.initialize_field(2, 0, initializer, initializer.field_writes.first)
      self.class.issue(@inventory, @method, @formals, operations)
    end

    def with_forged_local_receiver_for_spec : ProjectNativeInstanceMethodIR
      operations = @operations.dup
      call = operations[-2]
      operations[-2] = ProjectNativeInstanceIROperation.call_int32(3, 0, call.scalar_call.not_nil!, call.source)
      self.class.issue(@inventory, @method, @formals, operations)
    end

    def with_forged_allocated_return_for_spec : ProjectNativeInstanceMethodIR
      operations = @operations.dup
      operations[-1] = ProjectNativeInstanceIROperation.return_value(0, operations.last.source)
      self.class.issue(@inventory, @method, @formals, operations)
    end

    def with_swapped_reference_return_for_spec : ProjectNativeInstanceMethodIR
      returned = @operations.first
      wrong_formal = 1 - returned.left_id.not_nil!
      operation = ProjectNativeInstanceIROperation.return_value(wrong_formal, returned.source)
      self.class.issue(@inventory, @method, @formals, [operation])
    end

    def with_forged_reference_tail_for_spec(*, omit_store : Bool = false) : ProjectNativeInstanceMethodIR
      tail = @reference_tail.not_nil!
      call = tail.call.not_nil!
      if omit_store
        changed = ProjectNativeInstanceReferenceTail.new(tail.base_value, tail.base_source, nil, call)
      else
        swapped = ProjectNativeInstanceReferenceTailCall.new(@method, call.source, call.comparison, call.decrement)
        changed = ProjectNativeInstanceReferenceTail.new(tail.base_value, tail.base_source, tail.store, swapped)
      end
      self.class.issue(@inventory, @method, @formals, @operations, changed)
    end
  end

  class ProjectNativeInstanceProgram
    def with_thread_capture_for_spec(slot : Int32) : ProjectNativeInstanceProgram
      thread = joined_thread.not_nil!
      with_thread_binding_for_spec(thread.capture, thread.published_at, ProjectNativeInstanceRootRef.new(slot))
    end

    def with_thread_binding_for_spec(call : ProjectNativeInstanceInvocation, published_at : ProjectHirNodeHandle,
                                     receiver : ProjectNativeInstanceReference = call.receiver) : ProjectNativeInstanceProgram
      instructions = @instructions.map do |instruction|
        next instruction unless instruction.is_a?(ProjectNativeInstanceJoinedThreadInstruction)
        forged = ProjectNativeInstanceInvocation.issue(
          0, receiver, call.method_ir, call.argument, call.argument_source, call.source,
        )
        ProjectNativeInstanceJoinedThreadInstruction.issue(
          instruction.initialization_source, published_at, instruction.getter_call ? instruction.invocation : forged,
          instruction.output_binding, instruction.source, instruction.getter_call ? forged : nil,
        )
      end
      self.class.issue(@inventory, @core_bindings, instructions, @require_order)
    end

    def with_retention_operand_for_spec(slot : Int32) : ProjectNativeInstanceProgram
      instructions = @instructions.map do |instruction|
        if instruction.is_a?(ProjectNativeInstanceConstructInstruction) && instruction.initial_values.first.is_a?(ProjectNativeInstanceRootRef)
          ProjectNativeInstanceConstructInstruction.issue(
            instruction.logical_object_id,
            instruction.local_name,
            instruction.klass,
            instruction.initializer,
            [ProjectNativeInstanceRootRef.new(slot)] of Int32 | ProjectNativeInstanceRootRef,
            instruction.argument_sources,
            instruction.call_source,
            instruction.source,
          )
        else
          instruction
        end
      end
      self.class.issue(@inventory, @core_bindings, instructions, @require_order)
    end
  end

  # Observe the same plan and input file consumed by the real backend in specs.
  class LLVMNativeInstanceBackend
    def compile(
      plan : ProjectNativeInstanceEmissionPlan,
      staging_directory : String,
      mode : String = "release",
    ) : NativeInstanceArtifact
      SpecSupport::NativeInstanceEmissionObservation.active.try &.read_plan(plan)
      previous_def
    end

    private def run_tool!(name : String, arguments : Array(String)) : Nil
      if observation = SpecSupport::NativeInstanceEmissionObservation.active
        if name == "llvm_as"
          observation.before_assembly(arguments.first)
        elsif name == "llc" && (inspect_bitcode = observation.inspect_bitcode)
          inspect_bitcode.call(arguments[arguments.index!("-o") - 1])
        elsif name == "clang" && (object = observation.link_object)
          arguments = arguments + [object]
        end
      end
      previous_def(name, arguments)
    end
  end
end
