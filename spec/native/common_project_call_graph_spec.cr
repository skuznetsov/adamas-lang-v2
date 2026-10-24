require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../../src/adamas_v2/native/project_call_resolver"
require "../../src/adamas_v2/native/project_scalar_lowering"

private PROJECT_CALL_GRAPH_MANIFEST = File.expand_path("../../tools/native/toolchain-manifest.json", __DIR__)
private PROJECT_CALL_GRAPH_TARGET   = "aarch64-apple-darwin25.6.0"

private class ProjectCallGraphWorkspace
  getter root : String

  @owned : Bool
  @identity : File::Info?

  def initialize(
    @root_source : String,
    @helper_source : String,
    extra_sources : Hash(String, String) = {} of String => String,
  )
    @root = ""
    @owned = false
    @identity = nil
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-call-graph-#{Random::Secure.rand(UInt64).to_s(16)}")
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
    raise "could not reserve a private project call-graph workspace" unless @owned
    begin
      verify_identity!
      FileUtils.mkdir_p(File.join(@root, "lib"), 0o700)
      File.write(File.join(@root, "main.cr"), @root_source)
      File.write(File.join(@root, "lib/calls.cr"), @helper_source)
      extra_sources.each do |relative, source|
        path = File.join(@root, relative)
        FileUtils.mkdir_p(File.dirname(path), 0o700)
        File.write(path, source)
      end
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
    raise "call-graph workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "call-graph workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "call-graph workspace identity changed" unless identity = @identity
    raise "call-graph workspace identity changed" unless identity.same_file?(info)
  end
end

private def project_call_graph_parse(workspace : ProjectCallGraphWorkspace) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-call-graph-spec",
    resolution_root_id: "project-call-graph-root"
  )
  session_budget = AdamasV2::CompileSessionBudget.new(
    max_units: 5,
    max_require_edges: 4,
    max_dependency_depth: 4,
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

private def project_call_graph_index_budget : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 5,
    max_nodes: 20_000_i64,
    max_require_edges: 4_i64,
    max_events: 20_000_i64,
    max_unit_depth: 4,
    max_ast_depth: 256,
    max_total_source_bytes: 65_536_i64
  )
end

private def project_call_graph_hir_snapshot(
  parsed : AdamasV2::ParsedSourceSnapshot,
) : AdamasV2::ProjectHirSourceSnapshot
  result = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, project_call_graph_index_budget)
  result.should be_a(AdamasV2::ProjectHirSourceSnapshot)
  result.as(AdamasV2::ProjectHirSourceSnapshot)
end

private def project_call_graph_no_artifacts(
  workspace : ProjectCallGraphWorkspace,
  output : String,
) : Nil
  File.exists?(output).should be_false
  File.symlink?(output).should be_false
  Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
end

private def project_call_graph_refuse(
  root_source : String,
  helper_source : String,
  expected_code : AdamasV2::NativeDiagnosticCode,
  extra_sources : Hash(String, String) = {} of String => String,
) : Nil
  workspace = ProjectCallGraphWorkspace.new(root_source, helper_source, extra_sources)
  output = workspace.absolute("native-output")
  begin
    result = AdamasV2::NativeSliceCompiler.new(PROJECT_CALL_GRAPH_MANIFEST).compile(
      project_call_graph_parse(workspace),
      output,
      PROJECT_CALL_GRAPH_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.diagnostic.not_nil!.code.should eq(expected_code), result.diagnostic.not_nil!.message
    project_call_graph_no_artifacts(workspace, output)
  ensure
    workspace.remove
  end
end

private def project_call_graph_exec(
  root_source : String,
  helper_source : String,
  expected_stdout : String,
  extra_sources : Hash(String, String) = {} of String => String,
) : Nil
  workspace = ProjectCallGraphWorkspace.new(root_source, helper_source, extra_sources)
  output = workspace.absolute("native-output")
  begin
    result = AdamasV2::NativeSliceCompiler.new(PROJECT_CALL_GRAPH_MANIFEST).compile(
      project_call_graph_parse(workspace),
      output,
      PROJECT_CALL_GRAPH_TARGET,
      "debug",
      true
    )
    unless result.success?
      project_call_graph_no_artifacts(workspace, output)
    end
    result.success?.should be_true, result.diagnostic.try(&.message)
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
    stdout.to_s.should eq(expected_stdout)
    stderr.to_s.should eq("")
  ensure
    workspace.remove
  end
end

describe "common project call graph" do
  it "executes argument-dependent free and nominal bodies over a mixed reachable graph" do
    workspace = ProjectCallGraphWorkspace.new(
      <<-CR,
        require "./lib/calls"
        Inner.run(20) * 1000 + Inner.run(40) + bridge(10)
        CR
      <<-CR
        def increment(x : ::Int32) : ::Int32
          x + 1
        end

        class Inner
          def self.run(x : ::Int32) : ::Int32
            increment(increment(x))
          end
        end

        def bridge(x : ::Int32) : ::Int32
          Inner.run(x) + increment(x)
        end
        CR
    )
    output = workspace.absolute("native-output")
    begin
      parsed = project_call_graph_parse(workspace)
      parsed.sources.units.size.should eq(2)
      result = AdamasV2::NativeSliceCompiler.new(PROJECT_CALL_GRAPH_MANIFEST).compile(
        parsed,
        output,
        PROJECT_CALL_GRAPH_TARGET,
        "debug",
        true
      )
      unless result.success?
        project_call_graph_no_artifacts(workspace, output)
      end
      result.success?.should be_true, result.diagnostic.try(&.message)
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
      stdout.to_s.should eq("VALUE 22065\n")
      stderr.to_s.should eq("")
    ensure
      workspace.remove
    end
  end

  it "reaches two distinct public self methods in one class through mixed call edges" do
    workspace = ProjectCallGraphWorkspace.new(
      <<-ROOT,
        require "./lib/calls"
        Pair.first(3) * 100 + Pair.second(5) + bridge(7)
        ROOT
      <<-HELPER
        def leaf(value : ::Int32) : ::Int32
          value + 1
        end

        class Pair
          def self.first(value : ::Int32) : ::Int32
            leaf(value)
          end

          def self.second(value : ::Int32) : ::Int32
            Pair.first(value) + leaf(value)
          end
        end

        def bridge(value : ::Int32) : ::Int32
          Pair.second(value) + leaf(value)
        end
        HELPER
    )
    output = workspace.absolute("native-output")
    begin
      result = AdamasV2::NativeSliceCompiler.new(PROJECT_CALL_GRAPH_MANIFEST).compile(
        project_call_graph_parse(workspace),
        output,
        PROJECT_CALL_GRAPH_TARGET,
        "debug",
        true
      )
      unless result.success?
        project_call_graph_no_artifacts(workspace, output)
      end
      result.success?.should be_true, result.diagnostic.try(&.message)
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
      stdout.to_s.should eq("VALUE 436\n")
      stderr.to_s.should eq("")
    ensure
      workspace.remove
    end
  end

  it "keeps same-basename classes in distinct module slots" do
    project_call_graph_exec(
      <<-ROOT,
        require "./lib/calls"
        DemoA::Counter.step(41) * 1000 + DemoB::Counter.step(41)
        ROOT
      <<-HELPER,
        module DemoA
          class Counter
            def self.step(value : ::Int32) : ::Int32
              value + 1
            end
          end
        end

        module DemoB
          class Counter
            def self.step(value : ::Int32) : ::Int32
              value + 2
            end
          end
        end
        HELPER
      "VALUE 42043\n"
    )
  end

  it "resolves a reopened namespaced class across required source units" do
    extra_source = <<-MORE
      module AdamasV2
        module Demo
          class Counter
            def self.plus_two(value : ::Int32) : ::Int32
              value + 2
            end
          end
        end
      end
      MORE
    extra_sources = {"lib/more.cr" => extra_source}
    project_call_graph_exec(
      <<-ROOT,
        require "./lib/calls"
        AdamasV2::Demo::Counter.step(41) + AdamasV2::Demo::Counter.plus_two(40)
        ROOT
      <<-HELPER,
        require "./more"
        module AdamasV2
          module Demo
            class Counter
              def self.step(value : ::Int32) : ::Int32
                value + 1
              end
            end
          end
        end
        HELPER
      "VALUE 84\n",
      extra_sources
    )
  end

  it "resolves a relative sibling static call from a nested lexical owner" do
    project_call_graph_exec(
      <<-ROOT,
        require "./lib/calls"
        Demo::Probe.run(41)
        ROOT
      <<-HELPER,
        module Demo
          class Helper
            def self.step(value : ::Int32) : ::Int32
              value + 1
            end
          end

          class Probe
            def self.run(value : ::Int32) : ::Int32
              Helper.step(value) + 1
            end
          end
        end
        HELPER
      "VALUE 43\n"
    )
  end

  it "executes a leading absolute receiver path at project root" do
    project_call_graph_exec(
      <<-ROOT,
        require "./lib/calls"
        ::Demo::Counter.step(21)
        ROOT
      <<-HELPER,
        module Demo
          class Counter
            def self.step(value : ::Int32) : ::Int32
              value + 1
            end
          end
        end
        HELPER
      "VALUE 22\n"
    )
  end

  it "keeps an absolute receiver rooted despite a nearer shadowing namespace" do
    project_call_graph_exec(
      <<-ROOT,
        require "./lib/calls"
        Outer::Probe.run(21)
        ROOT
      <<-HELPER,
        module Demo
          class Counter
            def self.step(value : ::Int32) : ::Int32
              value + 1
            end
          end
        end

        module Outer
          module Demo
            class Counter
              def self.step(value : ::Int32) : ::Int32
                value + 100
              end
            end
          end

          class Probe
            def self.run(value : ::Int32) : ::Int32
              ::Demo::Counter.step(value)
            end
          end
        end
        HELPER
      "VALUE 22\n"
    )
  end

  it "refuses a nearer class missing the called method instead of falling back outward" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        Outer::Inner::Probe.run(1)
        ROOT
      <<-HELPER,
        module Outer
          class Counter
            def self.step(value : ::Int32) : ::Int32
              value + 100
            end
          end

          module Inner
            class Counter
              def self.other(value : ::Int32) : ::Int32
                value
              end
            end

            class Probe
              def self.run(value : ::Int32) : ::Int32
                Counter.step(value)
              end
            end
          end
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall
    )
  end

  it "refuses executable module-body statements before compiling nested class methods" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        Demo::Counter.step(41)
        ROOT
      <<-HELPER,
        module Demo
          trigger(1)
          class Counter
            def self.step(value : ::Int32) : ::Int32
              value + 1
            end
          end
        end

        def trigger(value : ::Int32) : ::Int32
          value
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
  end

  it "refuses static methods under a generic module namespace" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        Box::Counter.step(41)
        ROOT
      <<-HELPER,
        module Box(T)
          class Counter
            def self.step(value : ::Int32) : ::Int32
              value + 1
            end
          end
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
  end

  it "refuses qualified module declaration headers in the lexical graph profile" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        Demo::Inner::Counter.step(41)
        ROOT
      <<-HELPER,
        module Demo::Inner
          class Counter
            def self.step(value : ::Int32) : ::Int32
              value + 1
            end
          end
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
  end

  it "refuses absolute module declaration headers in the lexical graph profile" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        Demo::Counter.step(41)
        ROOT
      <<-HELPER,
        module ::Demo
          class Counter
            def self.step(value : ::Int32) : ::Int32
              value + 1
            end
          end
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
  end

  it "rejects a lowered function or method body whose result disagrees with its declaration" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        bad(1)
        ROOT
      <<-HELPER,
        def bad(x : Int32) : Int32
          x > 0
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::InvalidType
    )
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        bad(1)
        ROOT
      <<-HELPER,
        def bad(x : ::Int32) : ::Int32
          x > 0
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::InvalidType
    )
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        Bad.run(1)
        ROOT
      <<-HELPER,
        class Bad
          def self.run(x : Int32) : Int32
            x > 0
          end
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::InvalidType
    )
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        Bad.run(1)
        ROOT
      <<-HELPER,
        class Bad
          def self.run(x : ::Int32) : ::Int32
            x > 0
          end
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::InvalidType
    )
  end

  it "keeps relative-type missing calls on the existing legacy refusal path" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        bridge(10)
        ROOT
      <<-HELPER,
        def increment(x : Int32) : Int32
          x + 1
        end

        def bridge(x : Int32) : Int32
          increment(x) + missing(x)
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall
    )
  end

  it "does not publish a graph body while another explicit-signature call remains unresolved" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        bridge(10)
        ROOT
      <<-HELPER,
        def increment(x : ::Int32) : ::Int32
          x + 1
        end

        def bridge(x : ::Int32) : ::Int32
          increment(x) + missing(x)
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall
    )
  end

  it "rejects a Bool actual for an explicit ::Int32 graph formal" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        bridge(true)
        ROOT
      <<-HELPER,
        def bridge(value : ::Int32) : ::Int32
          value
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::InvalidType
    )
  end

  it "rejects a HIR handle minted by a different capture even for identical source bytes" do
    first = ProjectCallGraphWorkspace.new("1 + 2\n", "")
    second = ProjectCallGraphWorkspace.new("1 + 2\n", "")
    begin
      first_parsed = project_call_graph_parse(first)
      second_parsed = project_call_graph_parse(second)
      first_snapshot = project_call_graph_hir_snapshot(first_parsed)
      second_snapshot = project_call_graph_hir_snapshot(second_parsed)
      root_key = first_parsed.sources.root
      tree = first_parsed.parses[root_key].tree.not_nil!
      handle = first_snapshot.handle(root_key, tree, tree.root)
      first_snapshot.resolve(handle).ref.should eq(tree.root)
      error = expect_raises(ArgumentError) do
        second_snapshot.resolve(handle)
      end
      error.message.should eq("HIR node handle belongs to another snapshot")
    ensure
      first.remove
      second.remove
    end
  end
end
