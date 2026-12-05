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
      getter program : ProjectNativeInstanceProgram
      getter source_snapshot : ProjectHirSourceSnapshot
      getter source_units : Array(SourceUnitKey)
      getter manifest_sha256 : String

      def initialize(plan : ProjectNativeInstanceEmissionPlan)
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
        @escape_by_allocation = @program.constructions.to_h do |allocation|
          {allocation.logical_object_id, :unknown}
        end
      end
    end

    class NativeInstanceEmissionObservation
      METADATA = "!adamas_handoff_probe = !{!9999}\n!9999 = !{i32 1}\n"

      @@active : self? = nil

      getter report : NativeInstanceReceiverReport? = nil
      getter assembler_input : String? = nil

      def initialize(@report_enabled : Bool, @add_metadata : Bool)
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
        if @add_metadata
          File.open(path, "a") { |file| file << METADATA }
        end
        @assembler_input = File.read(path)
      end
    end
  end

  class ProjectNativeInstanceMethodIR
    def with_swapped_reference_return_for_spec : ProjectNativeInstanceMethodIR
      returned = @operations.first
      wrong_formal = 1 - returned.left_id.not_nil!
      operation = ProjectNativeInstanceIROperation.return_value(wrong_formal, returned.source)
      self.class.issue(@inventory, @method, @formals, [operation])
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
      if name == "llvm_as"
        SpecSupport::NativeInstanceEmissionObservation.active.try &.before_assembly(arguments.first)
      end
      previous_def
    end
  end
end
