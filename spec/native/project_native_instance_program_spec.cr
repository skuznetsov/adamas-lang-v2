require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private INSTANCE_PROGRAM_PROJECT = File.realpath(File.expand_path("fixtures/instance-bridge-basic", __DIR__))

private def instance_program_budget : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 8,
    max_nodes: 20_000_i64,
    max_require_edges: 16_i64,
    max_events: 20_000_i64,
    max_unit_depth: 4,
    max_ast_depth: 256,
    max_total_source_bytes: 65_536_i64,
  )
end

private def capture_instance_program_origins(project_root : String, workspace_id : String) : AdamasV2::ProjectSourceOrigins
  provider = AdamasV2::FileSourceProvider.new(
    project_root: project_root,
    workspace_id: workspace_id,
    resolution_root_id: "#{workspace_id}-root",
  )
  session = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 8,
      max_require_edges: 16,
      max_dependency_depth: 4,
      max_file_bytes: 16_384_i64,
      max_aggregate_bytes: 65_536_i64,
      parse_budget: AdamasV2::ParseBudget.new,
    ),
  )
  parsed = session.run(root_path: File.expand_path("main.cr", project_root))
  unless parsed.readiness == AdamasV2::CompileReadiness::ReadyForSemanticPhase
    detail = parsed.diagnostics.map { |diagnostic| "#{diagnostic.phase}/#{diagnostic.code}: #{diagnostic.message}" }.join("\n")
    raise "compile session is not ready: #{detail}"
  end
  parsed.diagnostic_count.should eq(0)
  sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, instance_program_budget)
  sealed.should be_a(AdamasV2::ProjectSourceOriginsSealed)
  sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
end

private def build_instance_program(project_root : String, workspace_id : String) : Tuple(AdamasV2::ProjectSourceOrigins, AdamasV2::ProjectNativeInstanceProgram)
  origins = capture_instance_program_origins(project_root, workspace_id)
  built_inventory = AdamasV2::ProjectNativeInstanceInventory.build(origins, instance_program_budget)
  unless built_inventory.is_a?(AdamasV2::ProjectNativeInstanceInventoryBuilt)
    rejected = built_inventory.as(AdamasV2::ProjectNativeInstanceInventoryRejected)
    raise "inventory rejected: #{rejected.code}: #{rejected.message}"
  end
  inventory = built_inventory.as(AdamasV2::ProjectNativeInstanceInventoryBuilt).inventory
  environment = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
  bindings_result = AdamasV2::ProjectNativeCoreBindingSet.build(environment, inventory)
  unless bindings_result.is_a?(AdamasV2::ProjectNativeCoreBindingsBuilt)
    rejected = bindings_result.as(AdamasV2::ProjectNativeCoreBindingsRejected)
    raise "core bindings rejected: #{rejected.code}: #{rejected.message}"
  end
  bindings = bindings_result.as(AdamasV2::ProjectNativeCoreBindingsBuilt).bindings
  result = AdamasV2::ProjectNativeInstanceProgramBuilder.build(inventory, bindings)
  case result
  when AdamasV2::ProjectNativeInstanceProgramBuilt
    {origins, result.program}
  when AdamasV2::ProjectNativeInstanceProgramRejected
    raise "program rejected: #{result.code}: #{result.message}"
  else
    raise "program builder returned an unknown result"
  end
end

describe "whole-source native instance program IR" do
  it "lowers the original two-object Cell source into source-owned receiver and checked-add operations" do
    origins, program = build_instance_program(INSTANCE_PROGRAM_PROJECT, "native-instance-program")
    origins.origin_count.should eq(2)
    origins.require_edge_count.should eq(1)
    program.root_slot_count.should eq(2)
    program.field_carriers_for(program.instance_classes.first).should eq([AdamasV2::ProjectNativeInstanceScalarKind::Int32])
    program.constructions.map(&.logical_object_id).should eq([0, 1])
    program.constructions.map(&.local_name).should eq(["first", "second"])
    program.constructions.map(&.initial_value).should eq([7, 19])
    program.invocations.map(&.result_id).should eq([0, 1])
    program.invocations.map(&.receiver.as(AdamasV2::ProjectNativeInstanceRootRef).slot).should eq([0, 1])
    program.invocations.map(&.argument).should eq([3, 5])
    program.invocations.map(&.method_ir.method.name).should eq(["add", "add"])
    program.additions.map(&.binding.operation).should eq([AdamasV2::ProjectNativeCoreBindingOperation::Int32CheckedAdd])
    program.outputs.size.should eq(1)
    program.outputs.first.binding.effect.should eq(AdamasV2::ProjectNativeCoreEffect::WritesStdout)
    program.outputs.first.binding.selected_signature.should eq("pinned free ::puts(*objects) : ::Nil with one source-proven ::Int32 argument")
    program.require_order.last.should eq(origins.root_origin.unit_key)
  end

  it "uses inventory identity and source order for renamed owners, three objects, aliases, reordered calls, and repeated puts" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-generic", __DIR__))
    origins, program = build_instance_program(project, "native-instance-generic")
    origins.origin_count.should eq(3)
    origins.require_edge_count.should eq(2)
    program.root_slot_count.should eq(3)
    program.constructions.map(&.logical_object_id).should eq([0, 1, 2])
    program.constructions.map(&.local_name).should eq(["first_item", "second_item", "third_item"])
    program.constructions.map(&.initial_value).should eq([7, 19, 29])
    program.constructions.map(&.initializer.klass.type_key.qualified_name).should eq(["Left::Cell", "Right::Cell", "Right::Cell"])
    program.aliases.map(&.local_name).should eq(["alias_item"])
    program.aliases.map(&.reference.as(AdamasV2::ProjectNativeInstanceRootRef).slot).should eq([0])
    program.instance_classes.map(&.type_key.qualified_name).should eq(["Left::Cell", "Right::Cell"])
    program.instance_classes.map(&.fields.first.name).should eq(["value", "value"])
    program.instance_classes.map(&.methods.last.name).should eq(["shift", "shift"])
    program.instance_classes.first.type_key.same_type?(program.instance_classes.last.type_key).should be_false
    program.invocations.map(&.receiver.as(AdamasV2::ProjectNativeInstanceRootRef).slot).should eq([2, 0, 0, 1])
    program.invocations.map(&.argument).should eq([11, 4, 2, 5])
    program.invocations.map(&.method_ir.method.name).should eq(["shift", "shift", "shift", "shift"])
    program.additions.size.should eq(2)
    program.outputs.size.should eq(2)
    program.outputs.all? { |output| output.binding.effect.writes_stdout? }.should be_true
    program.require_order.last.should eq(origins.root_origin.unit_key)
  end
end

describe "whole-source native instance emission" do
  it "builds and runs generic source-derived operations at O2 and O3" do
    project = File.realpath(File.expand_path("fixtures/instance-bridge-generic", __DIR__))
    pinned = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
    pinned[:success].should be_true
    pinned[:stdout].should_not be_empty

    _, program = build_instance_program(project, "native-instance-emission")
    runtime_facts = AdamasV2::NativeInstanceRuntimeFacts.load(AdamasV2::SpecSupport.toolchain_manifest_path)
    plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, runtime_facts)
    backend = AdamasV2::LLVMNativeInstanceBackend.new(AdamasV2::SpecSupport.toolchain_manifest_path)

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-program") do |run_root|
      {"release" => "release", "release-o3" => "release-o3"}.each do |label, mode|
        artifact = backend.compile(plan, File.join(run_root, label), mode)
        [artifact.executable_path, artifact.collector_path].each do |path|
          signature = AdamasV2::SpecSupport::NativeInstanceBridge.verify_strict_signature(path)
          unless signature[:success]
            raise "strict codesign verification failed for #{File.basename(path)} (#{signature[:exit_code]}): #{signature[:stdout]}#{signature[:stderr]}"
          end
        end
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(artifact.executable_path, [] of String, output: stdout, error: stderr, chdir: run_root)
        status.success?.should be_true
        stderr.to_s.should eq("")
        stdout.to_s.should eq(pinned[:stdout])
        File.file?(artifact.collector_path).should be_true
        File.file?(artifact.llvm_ir_path).should be_true
        File.file?(artifact.optimized_bitcode_path).should be_true
      end
    end
  end
end
