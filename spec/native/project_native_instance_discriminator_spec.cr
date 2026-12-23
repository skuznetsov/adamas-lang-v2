require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private def discriminator_budget : AdamasV2::ProjectNominalIndexBudget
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

private def capture_discriminator_origins(project_root : String, workspace_id : String) : AdamasV2::ProjectSourceOrigins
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
  sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, discriminator_budget)
  sealed.should be_a(AdamasV2::ProjectSourceOriginsSealed)
  sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
end

private def build_discriminator_program(project_root : String, workspace_id : String) : AdamasV2::ProjectNativeInstanceProgram
  origins = capture_discriminator_origins(project_root, workspace_id)
  built_inventory = AdamasV2::ProjectNativeInstanceInventory.build(origins, discriminator_budget)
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
    result.program
  when AdamasV2::ProjectNativeInstanceProgramRejected
    raise "program rejected: #{result.code}: #{result.message}"
  else
    raise "program builder returned an unknown result"
  end
end

private def discriminator_child_environment : Hash(String, String)
  {
    "HOME"   => ENV.fetch("HOME"),
    "TMPDIR" => ENV.fetch("TMPDIR"),
    "TMP"    => ENV.fetch("TMP", ENV.fetch("TMPDIR")),
    "TEMP"   => ENV.fetch("TEMP", ENV.fetch("TMPDIR")),
    "LANG"   => ENV.fetch("LANG", "C"),
    "LC_ALL" => ENV.fetch("LC_ALL", "C"),
  }
end

describe "source-generic native instance discriminators" do
  it "matches pinned Crystal for renaming, construction/call reordering, and an output-changing alias swap at O3" do
    fixture_root = File.realpath(File.expand_path("fixtures/instance-bridge-discriminators", __DIR__))
    repo_root = File.realpath(File.expand_path("../..", __DIR__))
    manifest = AdamasV2::SpecSupport.toolchain_manifest_path
    runtime_facts = AdamasV2::NativeInstanceRuntimeFacts.load(manifest)
    backend = AdamasV2::LLVMNativeInstanceBackend.new(manifest)
    child_env = discriminator_child_environment
    native_outputs = {} of String => String

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-discriminator") do |run_root|
      {
        "renamed",
        "reordered",
        "alias-first",
        "alias-second",
      }.each do |name|
        project_root = File.realpath(File.join(fixture_root, name))
        pin = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project_root)
        pin[:success].should be_true
        pin[:stdout].should_not be_empty

        program = build_discriminator_program(project_root, "native-discriminator-#{name}")
        plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(program, runtime_facts)
        artifact = backend.compile(plan, File.join(run_root, name, "artifact"), "release-o3")

        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(
          artifact.executable_path,
          [] of String,
          env: child_env,
          clear_env: true,
          output: stdout,
          error: stderr,
          chdir: run_root,
        )
        status.success?.should be_true
        stderr.to_s.should eq("")
        stdout.to_s.should eq(pin[:stdout])
        File.file?(artifact.executable_path).should be_true
        File.file?(artifact.collector_path.not_nil!).should be_true
        File.file?(artifact.optimized_bitcode_path).should be_true
        native_outputs[name] = stdout.to_s
      end
    end

    native_outputs["alias-first"].should_not eq(native_outputs["alias-second"])
  end
end
