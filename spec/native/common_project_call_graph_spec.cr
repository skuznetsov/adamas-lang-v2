require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../../src/adamas_v2/native/project_call_resolver"
require "../../src/adamas_v2/native/project_scalar_lowering"
require "../support/toolchain_manifest"

private PROJECT_CALL_GRAPH_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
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

private def project_call_graph_parse(
  workspace : ProjectCallGraphWorkspace,
  max_file_bytes : Int64 = 16_384_i64,
  max_aggregate_bytes : Int64 = 65_536_i64,
) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-call-graph-spec",
    resolution_root_id: "project-call-graph-root"
  )
  session_budget = AdamasV2::CompileSessionBudget.new(
    max_units: 5,
    max_require_edges: 4,
    max_dependency_depth: 4,
    max_file_bytes: max_file_bytes,
    max_aggregate_bytes: max_aggregate_bytes,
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

private def project_call_graph_stress_index_budget : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 5,
    max_nodes: 50_000_i64,
    max_require_edges: 4_i64,
    max_events: 50_000_i64,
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
  begin
    project_call_graph_refuse_parsed(workspace, project_call_graph_parse(workspace), expected_code)
  ensure
    workspace.remove
  end
end

private def project_call_graph_refuse_parsed(
  workspace : ProjectCallGraphWorkspace,
  parsed : AdamasV2::ParsedSourceSnapshot,
  expected_code : AdamasV2::NativeDiagnosticCode,
) : AdamasV2::NativeDiagnostic
  output = workspace.absolute("native-output")
  result = AdamasV2::NativeSliceCompiler.new(PROJECT_CALL_GRAPH_MANIFEST).compile(
    parsed,
    output,
    PROJECT_CALL_GRAPH_TARGET,
    "debug",
    true
  )
  result.success?.should be_false
  diagnostic = result.diagnostic.not_nil!
  diagnostic.code.should eq(expected_code), diagnostic.message
  project_call_graph_no_artifacts(workspace, output)
  diagnostic
end

private def project_call_graph_exec(
  root_source : String,
  helper_source : String,
  expected_stdout : String,
  extra_sources : Hash(String, String) = {} of String => String,
  profile : String = "debug",
) : Nil
  workspace = ProjectCallGraphWorkspace.new(root_source, helper_source, extra_sources)
  output = workspace.absolute("native-output")
  begin
    result = AdamasV2::NativeSliceCompiler.new(PROJECT_CALL_GRAPH_MANIFEST).compile(
      project_call_graph_parse(workspace),
      output,
      PROJECT_CALL_GRAPH_TARGET,
      profile,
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

private def project_call_graph_chain_source(length : Int32) : String
  String.build do |source|
    length.times do |index|
      source << "def chain_#{index}(x : ::Int32)\n"
      if index + 1 < length
        source << "  chain_#{index + 1}(x)\n"
      else
        source << "  x\n"
      end
      source << "end\n\n"
    end
  end
end

private def project_call_graph_nested_chain_source(length : Int32, group_depth : Int32, operator_depth : Int32) : String
  String.build do |source|
    length.times do |index|
      expression = index + 1 < length ? "chain_#{index + 1}(x)" : "x"
      group_depth.times { expression = "(#{expression})" }
      operator_depth.times { expression = "#{expression} + 0" }
      source << "def chain_#{index}(x : ::Int32) : ::Int32\n"
      source << "  #{expression}\n"
      source << "end\n\n"
    end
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

  it "refuses root abstract declarations after complete parsing without publishing an artifact" do
    workspace = ProjectCallGraphWorkspace.new("abstract def pending : Nil\n1\n", "")
    begin
      parsed = project_call_graph_parse(workspace)
      parsed.sources.units.size.should eq(1)
      root_parse = parsed.parses[parsed.sources.root]
      root_parse.status.should eq(AdamasV2::ParseStatus::Complete), root_parse.issue.try(&.message)
      root_parse.tree.not_nil!.nodes.count(&.kind.abstract_method_def?).should eq(1)
      project_call_graph_refuse_parsed(
        workspace,
        parsed,
        AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
      )
    ensure
      workspace.remove
    end
  end

  it "refuses a require-backed nominal abstract declaration after both units parse completely" do
    workspace = ProjectCallGraphWorkspace.new(
      "require \"./lib/calls\"\n1\n",
      "abstract class Base\n  abstract def pending(value : ::Int32) : Nil\nend\n"
    )
    begin
      parsed = project_call_graph_parse(workspace)
      parsed.sources.units.size.should eq(2)
      root_key = parsed.sources.root
      helper_key = parsed.sources.units.keys.find { |key| key != root_key }.not_nil!
      root_parse = parsed.parses[root_key]
      helper_parse = parsed.parses[helper_key]
      root_parse.status.should eq(AdamasV2::ParseStatus::Complete), root_parse.issue.try(&.message)
      helper_parse.status.should eq(AdamasV2::ParseStatus::Complete), helper_parse.issue.try(&.message)
      helper_parse.tree.not_nil!.nodes.count(&.kind.abstract_method_def?).should eq(1)
      project_call_graph_refuse_parsed(
        workspace,
        parsed,
        AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
      )
    ensure
      workspace.remove
    end
  end

  it "refuses root Yield after confirming the root unit parsed completely" do
    workspace = ProjectCallGraphWorkspace.new("yield\n", "")
    begin
      parsed = project_call_graph_parse(workspace)
      parsed.sources.units.size.should eq(1)

      root_key = parsed.sources.root
      root_parse = parsed.parses[root_key]
      root_parse.status.should eq(AdamasV2::ParseStatus::Complete), root_parse.issue.try(&.message)
      root_tree = root_parse.tree.not_nil!
      yields = root_tree.nodes.select(&.kind.yield?)
      yields.size.should eq(1)

      diagnostic = project_call_graph_refuse_parsed(
        workspace,
        parsed,
        AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
      )
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
      refused_span.validate_for!(root_parse.revision)
      refused_span.start_byte.should eq(yields.first.span.start_byte)
      refused_span.end_byte.should eq(yields.first.span.end_byte)
    ensure
      workspace.remove
    end
  end

  it "refuses Yield in a reached require-backed helper after both units parse completely" do
    workspace = ProjectCallGraphWorkspace.new(
      <<-ROOT,
        require "./lib/calls"
        yielded(41)
        ROOT
      <<-HELPER
        def yielded(value : ::Int32) : ::Int32
          yield
        end
        HELPER
    )
    begin
      parsed = project_call_graph_parse(workspace)
      units = parsed.sources.units
      units.size.should eq(2)

      root_key = parsed.sources.root
      helper_key = units.keys.find { |key| key != root_key }.not_nil!
      root_parse = parsed.parses[root_key]
      helper_parse = parsed.parses[helper_key]
      root_parse.status.should eq(AdamasV2::ParseStatus::Complete), root_parse.issue.try(&.message)
      helper_parse.status.should eq(AdamasV2::ParseStatus::Complete), helper_parse.issue.try(&.message)
      helper_tree = helper_parse.tree.not_nil!
      yields = helper_tree.nodes.select(&.kind.yield?)
      yields.size.should eq(1)

      diagnostic = project_call_graph_refuse_parsed(
        workspace,
        parsed,
        AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
      )
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
      refused_span.validate_for!(helper_parse.revision)
      refused_span.start_byte.should eq(yields.first.span.start_byte)
      refused_span.end_byte.should eq(yields.first.span.end_byte)
    ensure
      workspace.remove
    end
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

describe "shared inferred-result semantic bridge probe" do
  it "compiles plus_one with an inferred Int32 result through ProductCompiler and native emission" do
    workspace = ProjectCallGraphWorkspace.new(<<-ROOT, "")
      def plus_one(x : ::Int32)
        x + 1
      end
      plus_one(41)
      ROOT
    product_output = workspace.absolute("product-output")
    native_output = workspace.absolute("native-output")
    begin
      provider = AdamasV2::FileSourceProvider.new(
        project_root: workspace.root,
        workspace_id: "inferred-result-probe",
        resolution_root_id: "inferred-result-root"
      )
      session_budget = AdamasV2::CompileSessionBudget.new(
        max_units: 5,
        max_require_edges: 4,
        max_dependency_depth: 4,
        max_file_bytes: 16_384_i64,
        max_aggregate_bytes: 65_536_i64,
        parse_budget: AdamasV2::ParseBudget.new
      )
      session = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
        budget: session_budget
      )
      native = AdamasV2::NativeSliceCompiler.new(PROJECT_CALL_GRAPH_MANIFEST)
      product = AdamasV2::ProductCompiler.new(session: session, native_compiler: native).compile(
        root_path: workspace.absolute("main.cr"),
        output_directory: product_output,
        target: PROJECT_CALL_GRAPH_TARGET,
        mode: "debug"
      )
      product.snapshot.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      product.snapshot.diagnostic_count.should eq(0)
      product.compiled?.should be_true, product.native_result.try { |result| result.diagnostic.try { |diagnostic| span = diagnostic.range.as?(AdamasV2::SourceSpan); "#{diagnostic.code}: #{diagnostic.message}; bytes=#{span.try(&.start_byte)}..#{span.try(&.end_byte)}" } }
      harness = native.compile(product.snapshot, native_output, PROJECT_CALL_GRAPH_TARGET, "debug", true)
      harness.success?.should be_true, harness.diagnostic.try(&.message)
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Process.run(harness.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
      stdout.to_s.should eq("VALUE 42\n")
      stderr.to_s.should eq("")
    ensure
      workspace.remove
    end
  end

  it "infers omitted results through a nested reachable callable chain" do
    project_call_graph_exec(
      <<-ROOT,
        require "./lib/calls"
        bridge(40)
        ROOT
      <<-HELPER,
        def increment(value : ::Int32)
          value + 1
        end

        def bridge(value : ::Int32)
          increment(increment(value))
        end
        HELPER
      "VALUE 42\n"
    )
  end

  it "propagates an inferred Bool result through a typed call and LLVM result slot" do
    workspace = ProjectCallGraphWorkspace.new(
      <<-ROOT,
        require "./lib/calls"
        predicate(1)
        42
        ROOT
      <<-HELPER
        def predicate(value : ::Int32)
          value > 0
        end
        HELPER
    )
    output = workspace.absolute("native-output")
    begin
      parsed = project_call_graph_parse(workspace)
      sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, project_call_graph_index_budget)
      sealed.should be_a(AdamasV2::ProjectSourceOriginsSealed)
      origins = sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
      graph = AdamasV2::ProjectNativeCallGraphBuilder.build(origins, project_call_graph_index_budget)
      graph.should be_a(AdamasV2::ProjectNativeCallGraphReady), graph.as?(AdamasV2::ProjectNativeCallGraphRefused).try(&.diagnostic.message)
      program = graph.as(AdamasV2::ProjectNativeCallGraphReady).program
      program.callables.size.should eq(1)
      program.callables.first.result_type.should eq(AdamasV2::ScalarValueType::Bool)
      calls = program.main.nodes.select do |node|
        node.kind.function_call? && node.name == "predicate"
      end
      calls.size.should eq(1)
      calls.first.call_result_type.should eq(AdamasV2::ScalarValueType::Bool)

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
      llvm_ir = File.read(File.join(output, "module.ll"))
      llvm_ir.should contain("alloca i1, align 1")
      llvm_ir.should contain("load i1, ptr %callout")
      llvm_ir.should contain("store i1")
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
      stdout.to_s.should eq("VALUE 42\n")
      stderr.to_s.should eq("")
    ensure
      workspace.remove
    end
  end

  it "accepts an explicit ::Bool result through the checked call and native result slot" do
    workspace = ProjectCallGraphWorkspace.new(
      <<-ROOT,
        require "./lib/calls"
        predicate(1)
        42
        ROOT
      <<-HELPER
        def predicate(value : ::Int32) : ::Bool
          value > 0
        end
        HELPER
    )
    output = workspace.absolute("native-output")
    begin
      parsed = project_call_graph_parse(workspace)
      sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, project_call_graph_index_budget)
      sealed.should be_a(AdamasV2::ProjectSourceOriginsSealed)
      origins = sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
      graph = AdamasV2::ProjectNativeCallGraphBuilder.build(origins, project_call_graph_index_budget)
      graph.should be_a(AdamasV2::ProjectNativeCallGraphReady), graph.as?(AdamasV2::ProjectNativeCallGraphRefused).try(&.diagnostic.message)
      program = graph.as(AdamasV2::ProjectNativeCallGraphReady).program
      program.callables.size.should eq(1)
      program.callables.first.result_type.should eq(AdamasV2::ScalarValueType::Bool)
      calls = program.main.nodes.select do |node|
        node.kind.function_call? && node.name == "predicate"
      end
      calls.size.should eq(1)
      calls.first.call_result_type.should eq(AdamasV2::ScalarValueType::Bool)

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
      llvm_ir = File.read(File.join(output, "module.ll"))
      llvm_ir.should contain("alloca i1, align 1")
      llvm_ir.should contain("load i1, ptr %callout")
      llvm_ir.should contain("store i1")
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
      stdout.to_s.should eq("VALUE 42\n")
      stderr.to_s.should eq("")
    ensure
      workspace.remove
    end
  end

  it "executes a root runtime If controlled by a required Bool helper" do
    {"debug", "release"}.each do |profile|
      { {42, "VALUE 42\n"}, {0, "VALUE 0\n"} }.each do |value, expected_stdout|
        project_call_graph_exec(
          <<-ROOT,
            require "./lib/calls"
            if predicate(#{value})
              42
            else
              0
            end
            ROOT
          <<-HELPER,
            def predicate(value : ::Int32)
              value > 0
            end
            HELPER
          expected_stdout,
          profile: profile
        )
      end
    end
  end

  it "rejects arithmetic on an inferred Bool result without an artifact" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        predicate(1) + 1
        ROOT
      <<-HELPER,
        def predicate(value : ::Int32)
          value > 0
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::InvalidType
    )
  end

  it "refuses an inferred recursive callable before guessing its result" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        recursive(1)
        ROOT
      <<-HELPER,
        def recursive(value : ::Int32)
          recursive(value)
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::InvalidScalarTree
    )
  end

  it "refuses a recursive cycle mixing inferred and explicit results" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        inferred(1)
        ROOT
      <<-HELPER,
        def inferred(value : ::Int32)
          explicit(value)
        end

        def explicit(value : ::Int32) : ::Int32
          inferred(value)
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::InvalidScalarTree
    )
  end

  it "refuses a generated acyclic chain beyond the bounded recursive demand depth" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        chain_0(1)
        ROOT
      project_call_graph_chain_source(65),
      AdamasV2::NativeDiagnosticCode::BudgetExceeded
    )
  end

  it "executes an ordinary 64-callable graph chain within the recursive lower-node guard" do
    project_call_graph_exec(
      <<-ROOT,
        require "./lib/calls"
        chain_0(1)
        ROOT
      project_call_graph_chain_source(64),
      "VALUE 1\n"
    )
  end

  it "refuses combined deep expression and callable recursion and reuses the unwound budget" do
    deep = ProjectCallGraphWorkspace.new(
      <<-ROOT,
        require "./lib/calls"
        chain_0(1)
        ROOT
      project_call_graph_nested_chain_source(64, 80, 80)
    )
    shallow = ProjectCallGraphWorkspace.new(
      <<-ROOT,
        require "./lib/calls"
        reusable(0)
        ROOT
      <<-HELPER
        def reusable(value : ::Int32) : ::Int32
          value + 1
        end
        HELPER
    )
    output = deep.absolute("native-output")
    begin
      parse_budget = project_call_graph_stress_index_budget
      parsed = project_call_graph_parse(deep, 65_536_i64, 131_072_i64)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.diagnostic_count.should eq(0)
      sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, parse_budget)
      sealed.should be_a(AdamasV2::ProjectSourceOriginsSealed), sealed.as?(AdamasV2::ProjectSourceOriginsRejected).try(&.diagnostic.message)
      origins = sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins

      shared_budget = AdamasV2::ScalarCompileBudget.new
      refused = AdamasV2::ProjectNativeCallGraphBuilder.build(origins, parse_budget, shared_budget)
      refused.should be_a(AdamasV2::ProjectNativeCallGraphRefused)
      refused_diagnostic = refused.as(AdamasV2::ProjectNativeCallGraphRefused).diagnostic
      refused_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::BudgetExceeded)
      refused_diagnostic.message.should contain("active scalar lower-node depth")
      project_call_graph_no_artifacts(deep, output)

      product_refusal = AdamasV2::NativeSliceCompiler.new(PROJECT_CALL_GRAPH_MANIFEST).compile(
        parsed,
        output,
        PROJECT_CALL_GRAPH_TARGET,
        "debug",
        true
      )
      product_refusal.success?.should be_false
      product_diagnostic = product_refusal.diagnostic.not_nil!
      product_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::BudgetExceeded)
      product_diagnostic.message.should contain("active scalar lower-node depth")
      project_call_graph_no_artifacts(deep, output)

      shallow_parsed = project_call_graph_parse(shallow)
      shallow_sealed = AdamasV2::ProjectSourceOrigins.seal(shallow_parsed, project_call_graph_index_budget)
      shallow_sealed.should be_a(AdamasV2::ProjectSourceOriginsSealed)
      reused = AdamasV2::ProjectNativeCallGraphBuilder.build(
        shallow_sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins,
        project_call_graph_index_budget,
        shared_budget
      )
      reused.should be_a(AdamasV2::ProjectNativeCallGraphReady), reused.as?(AdamasV2::ProjectNativeCallGraphRefused).try(&.diagnostic.message)
    ensure
      deep.remove
      shallow.remove
    end
  end
end

describe "conditional callable-body graph controls" do
  it "executes a require-backed selected callable with condition and both If arms" do
    project_call_graph_exec(
      <<-ROOT,
        require "./lib/calls"
        choose(41) * 100 + choose(0)
        ROOT
      <<-HELPER,
        def positive(value : ::Int32) : ::Bool
          value > 0
        end

        def increment(value : ::Int32) : ::Int32
          value + 1
        end

        def choose(value : ::Int32) : ::Int32
          if positive(value)
            increment(value)
          else
            value
          end
        end
        HELPER
      "VALUE 4200\n"
    )
  end

  it "executes primitive-only nested If expressions through both runtime branches" do
    project_call_graph_exec(
      <<-ROOT,
        require "./lib/calls"
        adjust(41) * 100 + adjust(0)
        ROOT
      <<-HELPER,
        def adjust(value : ::Int32) : ::Int32
          if value > 0
            if value > 10
              value + 2
            else
              value + 1
            end
          else
            value
          end
        end
        HELPER
      "VALUE 4300\n"
    )
  end

  it "refuses a root typed local after complete parsing with its exact source span" do
    root_source = "result : ::Int32\nresult\n"
    workspace = ProjectCallGraphWorkspace.new(root_source, "")
    begin
      parsed = project_call_graph_parse(workspace)
      root_key = parsed.sources.root
      root_parse = parsed.parses[root_key]
      root_parse.status.should eq(AdamasV2::ParseStatus::Complete), root_parse.issue.try(&.message)
      tree = root_parse.tree.not_nil!
      declarations = tree.nodes.select(&.kind.typed_local_declaration?)
      declarations.size.should eq(1)
      declaration = declarations.first
      declaration.children.size.should eq(2)
      declaration_text = String.new(root_parse.revision.bytes[
        declaration.span.start_byte.to_i...declaration.span.end_byte.to_i,
      ])
      declaration_text.should eq("result : ::Int32")

      diagnostic = project_call_graph_refuse_parsed(
        workspace,
        parsed,
        AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
      )
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
      refused_span.validate_for!(root_parse.revision)
      refused_span.start_byte.should eq(declaration.span.start_byte)
      refused_span.end_byte.should eq(declaration.span.end_byte)
      String.new(root_parse.revision.bytes[
        refused_span.start_byte.to_i...refused_span.end_byte.to_i,
      ]).should eq(declaration_text)
    ensure
      workspace.remove
    end
  end

  it "refuses a selected helper typed local after both require units parse completely" do
    workspace = ProjectCallGraphWorkspace.new(
      <<-ROOT,
        require "./lib/calls"
        increment(41)
        ROOT
      <<-HELPER
        def increment(value : ::Int32) : ::Int32
          next_value : ::Int32 = value + 1
          next_value
        end
        HELPER
    )
    begin
      parsed = project_call_graph_parse(workspace)
      units = parsed.sources.units
      units.size.should eq(2)
      root_key = parsed.sources.root
      helper_key = units.keys.find { |key| key != root_key }.not_nil!
      root_parse = parsed.parses[root_key]
      helper_parse = parsed.parses[helper_key]
      root_parse.status.should eq(AdamasV2::ParseStatus::Complete), root_parse.issue.try(&.message)
      helper_parse.status.should eq(AdamasV2::ParseStatus::Complete), helper_parse.issue.try(&.message)

      helper_tree = helper_parse.tree.not_nil!
      declarations = helper_tree.nodes.select(&.kind.typed_local_declaration?)
      declarations.size.should eq(1)
      declaration = declarations.first
      declaration.children.size.should eq(3)
      declaration_text = String.new(helper_parse.revision.bytes[
        declaration.span.start_byte.to_i...declaration.span.end_byte.to_i,
      ])
      declaration_text.should eq("next_value : ::Int32 = value + 1")

      diagnostic = project_call_graph_refuse_parsed(
        workspace,
        parsed,
        AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
      )
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
      refused_span.validate_for!(helper_parse.revision)
      refused_span.start_byte.should eq(declaration.span.start_byte)
      refused_span.end_byte.should eq(declaration.span.end_byte)
      String.new(helper_parse.revision.bytes[
        refused_span.start_byte.to_i...refused_span.end_byte.to_i,
      ]).should eq(declaration_text)
    ensure
      workspace.remove
    end
  end

  it "rejects an unresolved call in an untaken selected If arm" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        choose(41)
        ROOT
      <<-HELPER,
        def choose(value : ::Int32) : ::Int32
          if value > 0
            value
          else
            missing_from_untaken_arm(value)
          end
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall
    )
  end

  it "rejects an invalid expression in an untaken selected If arm" do
    project_call_graph_refuse(
      <<-ROOT,
        require "./lib/calls"
        choose(41)
        ROOT
      <<-HELPER,
        def choose(value : ::Int32) : ::Int32
          if value > 0
            value
          else
            value + true
          end
        end
        HELPER
      AdamasV2::NativeDiagnosticCode::InvalidType
    )
  end

  it "does not demand an unresolved call from an unused callable If body" do
    project_call_graph_exec(
      <<-ROOT,
        require "./lib/calls"
        stable(42)
        ROOT
      <<-HELPER,
        def stable(value : ::Int32) : ::Int32
          value
        end

        def unused(value : ::Int32) : ::Int32
          if value > 0
            missing_from_unused(value)
          else
            value
          end
        end
        HELPER
      "VALUE 42\n"
    )
  end
end
