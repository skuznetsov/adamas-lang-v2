require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"

private PROJECT_NATIVE_CALL_GRAPH_PROGRAM_MANIFEST = File.expand_path("../../tools/native/toolchain-manifest.json", __DIR__)
private PROJECT_NATIVE_CALL_GRAPH_PROGRAM_TARGET   = "aarch64-apple-darwin25.6.0"

private class ProjectNativeCallGraphProgramSpecWorkspace
  getter root : String

  @owned : Bool
  @identity : File::Info?

  def initialize(@root_source : String, @helper_source : String? = nil)
    @root = ""
    @owned = false
    @identity = nil
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-call-graph-program-#{Random::Secure.rand(UInt64).to_s(16)}")
      begin
        Dir.mkdir(candidate, 0o700)
      rescue File::AlreadyExistsError
        next
      end
      @root = candidate
      @owned = true
      @identity = File.info(candidate, false)
      break
    end
    raise "could not reserve a private graph-program workspace" unless @owned
    begin
      verify_identity!
      if helper_source = @helper_source
        FileUtils.mkdir_p(File.join(@root, "lib"), 0o700)
        File.write(File.join(@root, "lib/calls.cr"), helper_source)
      end
      File.write(File.join(@root, "main.cr"), @root_source)
    rescue error : Exception
      remove
      raise error
    end
  end

  def absolute(path : String) : String
    File.expand_path(path, @root)
  end

  def remove : Nil
    return unless @owned
    current = File.info?(@root, false)
    return unless current && current.directory? && !current.symlink?
    return unless identity = @identity
    return unless identity.same_file?(current)
    FileUtils.rm_rf(@root)
    @owned = false
    @identity = nil
  end

  private def verify_identity! : Nil
    info = File.info(@root, false)
    raise "graph-program workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "graph-program workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "graph-program workspace identity changed" unless identity = @identity
    raise "graph-program workspace identity changed" unless identity.same_file?(info)
  end
end

private def project_native_call_graph_program_parse(
  workspace : ProjectNativeCallGraphProgramSpecWorkspace,
) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-native-call-graph-program-spec",
    resolution_root_id: "project-native-call-graph-program-root"
  )
  session_budget = AdamasV2::CompileSessionBudget.new(
    max_units: 2,
    max_require_edges: 1,
    max_dependency_depth: 1,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 65_536_i64,
    parse_budget: AdamasV2::ParseBudget.new
  )
  parsed = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: session_budget
  ).run(root_path: workspace.absolute("main.cr"))
  parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
  parsed.diagnostic_count.should eq(0)
  parsed.parses.values.each { |parse| parse.status.should eq(AdamasV2::ParseStatus::Complete) }
  parsed
end

private def project_native_call_graph_program_assert_no_artifacts(
  workspace : ProjectNativeCallGraphProgramSpecWorkspace,
  output : String,
) : Nil
  File.exists?(output).should be_false
  File.symlink?(output).should be_false
  Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
end

private def project_native_call_graph_program_refuse(
  root_source : String,
  helper_source : String,
  expected_code : AdamasV2::NativeDiagnosticCode,
  expected_reason : String,
) : Nil
  workspace = ProjectNativeCallGraphProgramSpecWorkspace.new(root_source, helper_source)
  output = workspace.absolute("native-output")
  begin
    result = AdamasV2::NativeSliceCompiler.new(PROJECT_NATIVE_CALL_GRAPH_PROGRAM_MANIFEST).compile(
      project_native_call_graph_program_parse(workspace),
      output,
      PROJECT_NATIVE_CALL_GRAPH_PROGRAM_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(expected_code)
    diagnostic.message.should contain(expected_reason)
    project_native_call_graph_program_assert_no_artifacts(workspace, output)
  ensure
    workspace.remove
  end
end

describe "project native call-graph admission boundary" do
  it "refuses a reachable direct recursive callable without artifacts" do
    project_native_call_graph_program_refuse(
      <<-ROOT,
        require "./lib/calls"
        recur(1)
        ROOT
      <<-HELPER,
        def recur(value : ::Int32) : ::Int32
          recur(value)
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::InvalidScalarTree,
      "graph recursive callable cycle"
    )
  end

  it "refuses a reachable free-to-method-to-free cycle without artifacts" do
    project_native_call_graph_program_refuse(
      <<-ROOT,
        require "./lib/calls"
        Loop.run(1)
        ROOT
      <<-HELPER,
        def step(value : ::Int32) : ::Int32
          Loop.run(value)
        end

        class Loop
          def self.run(value : ::Int32) : ::Int32
            step(value)
          end
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::InvalidScalarTree,
      "graph recursive callable cycle"
    )
  end

  it "refuses ambiguous exact-signature declarations without artifacts" do
    project_native_call_graph_program_refuse(
      <<-ROOT,
        require "./lib/calls"
        duplicate(1)
        ROOT
      <<-HELPER,
        def duplicate(value : ::Int32) : ::Int32
          value
        end

        def duplicate(value : ::Int32) : ::Int32
          value + 1
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::InvalidType,
      "ambiguous graph callable declaration family"
    )
  end

  it "preserves legacy compilation for a root-only scalar expression" do
    workspace = ProjectNativeCallGraphProgramSpecWorkspace.new("1 + 2\n")
    output = workspace.absolute("native-output")
    begin
      result = AdamasV2::NativeSliceCompiler.new(PROJECT_NATIVE_CALL_GRAPH_PROGRAM_MANIFEST).compile(
        project_native_call_graph_program_parse(workspace),
        output,
        PROJECT_NATIVE_CALL_GRAPH_PROGRAM_TARGET,
        "debug",
        true
      )
      result.success?.should be_true, result.diagnostic.try(&.message)
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
      stdout.to_s.should eq("VALUE 3\n")
      stderr.to_s.should eq("")
    ensure
      workspace.remove
    end
  end
end
