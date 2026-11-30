require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private PROJECT_NATIVE_CALL_GRAPH_PROGRAM_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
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
  it "authenticates FunctionDef checked formal and result types against its source signature" do
    source = <<-CRYSTAL
      def identity(value : ::Int32) : ::Int32
        1
      end
      CRYSTAL

    workspace = ProjectNativeCallGraphProgramSpecWorkspace.new(source)
    begin
      parsed = project_native_call_graph_program_parse(workspace)
      budget = AdamasV2::ProjectNominalIndexBudget.new(
        max_units: 2,
        max_nodes: 1_024_i64,
        max_require_edges: 1_i64,
        max_events: 2_048_i64,
        max_unit_depth: 1,
        max_ast_depth: 64,
        max_total_source_bytes: 16_384_i64,
      )
      sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, budget).as(AdamasV2::ProjectSourceOriginsSealed)
      origins = sealed.origins
      bridge = AdamasV2::ProjectHirNativeSourceBridge.capture(origins, budget).as(AdamasV2::ProjectHirNativeSourceBridge)
      origin = origins.root_origin
      tree = origin.tree
      definition = tree.nodes.find(&.kind.function_def?).not_nil!
      body = tree.resolve(definition.children.last)
      roots = body.children.flat_map do |ref|
        child = tree.resolve(ref)
        child.kind.expressions? ? child.children : [ref]
      end
      span = AdamasV2::SourceSpan.new(
        origin.revision,
        tree.resolve(roots.first).span.start_byte,
        tree.resolve(roots.last).span.end_byte,
      )
      lowered = AdamasV2::ScalarLowerer.new(origin.revision).lower_roots(tree, roots, span)
      lowered.success?.should be_true, lowered.diagnostic.try(&.message)
      declaration = bridge.to_hir(origin.ref(definition.ref))
      body_handle = bridge.to_hir(origin.ref(body.ref))
      reference = AdamasV2::FunctionRef.new(AdamasV2::FunctionProgramOwner.issue, 0_i64)
      parents = AdamasV2::ProjectNativeCallGraphSourceValidator.parent_indexes(
        origins,
        AdamasV2::ScalarCompileBudget.new,
      )[origin.unit_key]

      entry_for = ->(parameter_types : Array(AdamasV2::ScalarValueType), result_type : AdamasV2::ScalarValueType) {
        AdamasV2::ProjectNativeCallGraphCallable.issue(
          reference,
          declaration,
          origin,
          declaration,
          body_handle,
          lowered.tree.not_nil!,
          parameter_types,
          result_type,
        )
      }
      error_for = ->(entry : AdamasV2::ProjectNativeCallGraphCallable) {
        begin
          AdamasV2::ProjectNativeCallGraphSourceValidator.validate_entry_shape!(bridge, entry, definition, body, parents)
          nil
        rescue error : ArgumentError
          error.message
        end
      }

      error_for.call(entry_for.call(
        [AdamasV2::ScalarValueType::Int32],
        AdamasV2::ScalarValueType::Int32,
      )).should be_nil
      error_for.call(entry_for.call(
        [AdamasV2::ScalarValueType::Bool],
        AdamasV2::ScalarValueType::Int32,
      )).should eq("graph callable formal type differs from checked signature")
      error_for.call(entry_for.call(
        [AdamasV2::ScalarValueType::Int32],
        AdamasV2::ScalarValueType::Bool,
      )).should eq("graph root callable declared result differs from checked body result")
    ensure
      workspace.remove
    end
  end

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
