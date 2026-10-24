require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"

private NATIVE_INSTANCE_LOAD_SAFETY_TARGET  = "aarch64-apple-darwin25.6.0"
private NATIVE_INSTANCE_LOAD_SAFETY_FIXTURE = File.realpath(File.expand_path("fixtures/instance-bridge-basic", __DIR__))
private NATIVE_INSTANCE_LOAD_SAFETY_REPO    = File.realpath(File.expand_path("../..", __DIR__))

private def native_instance_load_safety_driver(
  scratch : String,
  action : String?,
) : String
  repo_root = NATIVE_INSTANCE_LOAD_SAFETY_REPO
  adamas_require = "adamas_v2"
  support_require = "native_instance_bridge"
  manifest = File.join(repo_root, "tools/native/toolchain-manifest.json")
  output_path = File.join(scratch, "must-not-be-created")
  stage_path = File.join(scratch, "selected-stage")
  artifact_path = File.join(stage_path, "bundle/bin/program")

  String.build do |io|
    io << <<-CRYSTAL
      def native_instance_load_safety_origins(project_root : String, workspace_id : String) : AdamasV2::ProjectSourceOrigins
        provider = AdamasV2::FileSourceProvider.new(
          project_root: project_root,
          workspace_id: workspace_id,
          resolution_root_id: "\#{workspace_id}-root",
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
        unless parsed.readiness == AdamasV2::CompileReadiness::ReadyForSemanticPhase && parsed.diagnostic_count == 0
          raise "load-safety source session is not ready"
        end
        sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, AdamasV2::ProjectNominalIndexBudget.new(
          max_units: 8,
          max_nodes: 20_000_i64,
          max_require_edges: 16_i64,
          max_events: 20_000_i64,
          max_unit_depth: 4,
          max_ast_depth: 256,
          max_total_source_bytes: 65_536_i64,
        ))
        unless sealed.is_a?(AdamasV2::ProjectSourceOriginsSealed)
          raise "load-safety source closure could not be sealed"
        end
        sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
      end
    CRYSTAL
    io << "\n"
    io << <<-CRYSTAL
      module NativeInstanceLoadSafetyProbe
        @@runtime_facts_load_calls = 0
        @@backend_compile_calls = 0
        @@stage_factory_calls = 0
        @@result_kind = "none"

        def self.runtime_facts_load_calls : Int32
          @@runtime_facts_load_calls
        end

        def self.backend_compile_calls : Int32
          @@backend_compile_calls
        end

        def self.record_runtime_facts_load : Nil
          @@runtime_facts_load_calls += 1
        end

        def self.record_backend_compile : Nil
          @@backend_compile_calls += 1
        end

        def self.record_action(
          result_kind : String,
          stage_factory_calls : Int32,
        ) : Nil
          @@result_kind = result_kind
          @@stage_factory_calls = stage_factory_calls
        end

        def self.stage_factory_calls : Int32
          @@stage_factory_calls
        end

        def self.result_kind : String
          @@result_kind
        end

      end

    CRYSTAL
    io << "\nrequire #{adamas_require.inspect}\nrequire #{support_require.inspect}\n\n"
    io << "stage_path = #{stage_path.inspect}\nartifact_path = #{artifact_path.inspect}\noutput_path = #{output_path.inspect}\n\n"
    io << <<-CRYSTAL
      # The runtime hooks are wrapped after module loading. The sibling
      # discriminator proves same-signature wrappers observe an earlier
      # top-level call from a required file.
      module AdamasV2
        class NativeInstanceRuntimeFacts
          def self.load(manifest_path : String) : NativeInstanceRuntimeFacts
            NativeInstanceLoadSafetyProbe.record_runtime_facts_load
            previous_def
          end
        end

        class LLVMNativeInstanceBackend
          def compile(
            plan : ProjectNativeInstanceEmissionPlan,
            staging_directory : String,
            mode : String = "release",
          ) : NativeInstanceArtifact
            NativeInstanceLoadSafetyProbe.record_backend_compile
            previous_def
          end
        end
      end

    CRYSTAL
    io << "\n"
    if action
      io << "require \"./action\"\n"
    end
    io << <<-CRYSTAL
      puts "\#{NativeInstanceLoadSafetyProbe.runtime_facts_load_calls}:\#{NativeInstanceLoadSafetyProbe.backend_compile_calls}:\#{NativeInstanceLoadSafetyProbe.stage_factory_calls}:\#{NativeInstanceLoadSafetyProbe.result_kind}:\#{File.file?(artifact_path)}:\#{File.exists?(stage_path)}:\#{File.exists?(output_path)}"
    CRYSTAL
  end
end

private def native_instance_load_safety_action(
  scratch : String,
  fixture_root : String?,
  manifest_path : String,
  action : String,
) : String
  project_root = fixture_root || File.join(scratch, "not-selected-project")
  stage_path = File.join(scratch, "selected-stage")

  String.build do |io|
    io << <<-CRYSTAL
      project_root = #{project_root.inspect}
      stage_path = #{stage_path.inspect}
      manifest_path = #{manifest_path.inspect}
    CRYSTAL
    io << "\n"

    if action == "not-selected"
      io << <<-CRYSTAL
        FileUtils.mkdir_p(project_root)
        File.write(File.join(project_root, "main.cr"), "1\\n")
      CRYSTAL
      io << "\n"
    end

    io << "\n"
    io << <<-CRYSTAL
      origins = native_instance_load_safety_origins(project_root, "load-safety-#{action}")
      stage_factory_calls = 0
      result = if #{action.inspect} == "selected"
                 environment = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
                 AdamasV2::ProjectNativeInstanceSliceCompiler.new(manifest_path, environment).compile(
                   origins,
                   #{NATIVE_INSTANCE_LOAD_SAFETY_TARGET.inspect},
                   "release",
                   Proc(String).new do
                     stage_factory_calls += 1
                     stage_path
                   end,
                 )
               else
                 AdamasV2::ProjectNativeInstanceSliceCompiler.new(manifest_path, nil).compile(
                   origins,
                   #{NATIVE_INSTANCE_LOAD_SAFETY_TARGET.inspect},
                   "release",
                   Proc(String).new do
                     stage_factory_calls += 1
                     stage_path
                   end,
                 )
               end

      result_kind = case result
                    when AdamasV2::ProjectNativeInstanceSliceReady
                      "ready"
                    when AdamasV2::ProjectNativeInstanceSliceNotSelected
                      "not-selected"
                    when AdamasV2::ProjectNativeInstanceSliceRefused
                      "refused:\#{result.diagnostic.code}"
                    else
                      "unknown"
                    end
      NativeInstanceLoadSafetyProbe.record_action(
        result_kind,
        stage_factory_calls,
      )
    CRYSTAL
  end
end

private def run_native_instance_load_safety_child(
  scratch : String,
  action : String?,
  fixture_root : String? = nil,
) : NamedTuple(success: Bool, exit_code: Int32, stdout: String, stderr: String)
  project_root = File.join(scratch, action || "load-only")
  Dir.mkdir(project_root)
  manifest = File.join(NATIVE_INSTANCE_LOAD_SAFETY_REPO, "tools/native/toolchain-manifest.json")
  if action
    File.write(
      File.join(project_root, "action.cr"),
      native_instance_load_safety_action(scratch, fixture_root, manifest, action.not_nil!),
    )
  end
  File.write(File.join(project_root, "main.cr"), native_instance_load_safety_driver(scratch, action))
  original_crystal_path = ENV.fetch("CRYSTAL_PATH")
  workspace_paths = [
    File.join(NATIVE_INSTANCE_LOAD_SAFETY_REPO, "src"),
    File.join(NATIVE_INSTANCE_LOAD_SAFETY_REPO, "spec/support"),
  ]
  ENV["CRYSTAL_PATH"] = (workspace_paths + original_crystal_path.split(':')).uniq.join(':')
  AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project_root)
ensure
  ENV["CRYSTAL_PATH"] = original_crystal_path if original_crystal_path
end

private def native_instance_load_safety_counts(result : NamedTuple(success: Bool, exit_code: Int32, stdout: String, stderr: String)) : Array(String)
  result[:success].should be_true, "pinned child exited #{result[:exit_code]}: #{result[:stdout]}#{result[:stderr]}"
  result[:stdout].lines.last?.try(&.strip).not_nil!.split(':')
end

# Process-launch interception missed its direct positive control, so this spec
# makes no OS subprocess-count claim. It checks Adamas runtime facts/backend
# hooks and observes staging/output paths instead.
describe "native instance require-time load safety" do
  it "keeps runtime facts, backend, and output hooks untouched on module load" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-load-only") do |scratch|
      result = run_native_instance_load_safety_child(scratch, nil)
      counts = native_instance_load_safety_counts(result)
      counts.should eq(["0", "0", "0", "none", "false", "false", "false"])
    end
  end

  it "keeps runtime facts, backend, and staging hooks untouched when the selector returns NotSelected" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-not-selected") do |scratch|
      result = run_native_instance_load_safety_child(scratch, "not-selected")
      counts = native_instance_load_safety_counts(result)
      counts.should eq(["0", "0", "0", "not-selected", "false", "false", "false"])
    end
  end

  it "uses the same-signature tripwires on a real selected collaborator compile" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-selected") do |scratch|
      result = run_native_instance_load_safety_child(scratch, "selected", NATIVE_INSTANCE_LOAD_SAFETY_FIXTURE)
      counts = native_instance_load_safety_counts(result)
      counts.size.should eq(7)
      counts[0].should eq("1")
      counts[1].should eq("1")
      counts[2].should eq("1")
      counts[3].should eq("ready")
      counts[4].should eq("true")
      counts[5].should eq("true")
      counts[6].should eq("false")
    end
  end
end
