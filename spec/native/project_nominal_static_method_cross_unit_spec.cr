require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../../src/adamas_v2/native/project_call_resolver"
require "../../src/adamas_v2/native/project_scalar_lowering"
require "../support/toolchain_manifest"

private PROJECT_NOMINAL_CROSS_UNIT_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private PROJECT_NOMINAL_CROSS_UNIT_TARGET   = "aarch64-apple-darwin25.6.0"

private class ProjectNominalCrossUnitWorkspace
  getter root : String

  @owned : Bool
  @identity : File::Info?

  def initialize(@root_source : String, @helper_source : String)
    @root = ""
    @owned = false
    @identity = nil
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-nominal-cross-unit-#{Random::Secure.rand(UInt64).to_s(16)}")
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
    raise "could not reserve a private cross-unit native workspace" unless @owned
    begin
      verify_identity!
      FileUtils.mkdir_p(File.join(@root, "lib"), 0o700)
      File.write(File.join(@root, "main.cr"), @root_source)
      File.write(File.join(@root, "lib/candidate.cr"), @helper_source)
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
    raise "cross-unit workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "cross-unit workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "cross-unit workspace identity changed" unless identity = @identity
    raise "cross-unit workspace identity changed" unless identity.same_file?(info)
  end
end

private class ProjectNominalCrossUnitParserPort < AdamasV2::SingleUnitParserPort
  def parse(revision : AdamasV2::SourceRevision, budget : AdamasV2::ParseBudget) : AdamasV2::ParseResult
    AdamasV2::Parser.new(revision, budget).parse
  end
end

private def project_nominal_cross_unit_parse(
  workspace : ProjectNominalCrossUnitWorkspace,
) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-nominal-static-cross-unit-spec",
    resolution_root_id: "project-nominal-static-cross-unit-root"
  )
  session_budget = AdamasV2::CompileSessionBudget.new(
    max_units: 2,
    max_require_edges: 1,
    max_dependency_depth: 1,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 65_536_i64,
    parse_budget: AdamasV2::ParseBudget.new
  )
  AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: ProjectNominalCrossUnitParserPort.new,
    budget: session_budget
  ).run(root_path: workspace.absolute("main.cr"))
end

private def project_nominal_cross_unit_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def project_nominal_cross_unit_no_artifacts(
  workspace : ProjectNominalCrossUnitWorkspace,
  output : String,
) : Nil
  File.exists?(output).should be_false
  File.symlink?(output).should be_false
  Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
end

private def project_nominal_cross_unit_compile(
  workspace : ProjectNominalCrossUnitWorkspace,
  output : String,
) : AdamasV2::NativeCompileResult
  parsed = project_nominal_cross_unit_parse(workspace)
  parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
  parsed.sources.units.size.should eq(2)
  AdamasV2::NativeSliceCompiler.new(PROJECT_NOMINAL_CROSS_UNIT_MANIFEST).compile(
    parsed,
    output,
    PROJECT_NOMINAL_CROSS_UNIT_TARGET,
    "debug",
    true
  )
end

private def project_nominal_cross_unit_execute(
  root_source : String,
  helper_source : String,
  expected_value : Int32,
) : Nil
  workspace = ProjectNominalCrossUnitWorkspace.new(root_source, helper_source)
  output = workspace.absolute("native-output")
  begin
    result = project_nominal_cross_unit_compile(workspace, output)
    unless result.success?
      project_nominal_cross_unit_no_artifacts(workspace, output)
    end
    result.success?.should be_true, result.diagnostic.try(&.message)
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
    stdout.to_s.should eq("VALUE #{expected_value}\n")
    stderr.to_s.should eq("")
  ensure
    workspace.remove
  end
end

private def project_nominal_cross_unit_execute_and_check_reachable(
  root_source : String,
  helper_source : String,
  expected_value : Int32,
  expected_owners : Array(String),
  excluded_owners : Array(String),
) : Nil
  workspace = ProjectNominalCrossUnitWorkspace.new(root_source, helper_source)
  output = workspace.absolute("native-output")
  begin
    parsed = project_nominal_cross_unit_parse(workspace)
    parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
    parsed.sources.units.size.should eq(2)
    result = AdamasV2::NativeSliceCompiler.new(PROJECT_NOMINAL_CROSS_UNIT_MANIFEST).compile(
      parsed,
      output,
      PROJECT_NOMINAL_CROSS_UNIT_TARGET,
      "debug",
      true
    )
    unless result.success?
      project_nominal_cross_unit_no_artifacts(workspace, output)
    end
    result.success?.should be_true, result.diagnostic.try(&.message)
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
    stdout.to_s.should eq("VALUE #{expected_value}\n")
    stderr.to_s.should eq("")

    index_budget = AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 2,
      max_nodes: 20_000_i64,
      max_require_edges: 1_i64,
      max_events: 20_000_i64,
      max_unit_depth: 1,
      max_ast_depth: 256,
      max_total_source_bytes: 65_536_i64
    )
    source_seal = AdamasV2::ProjectSourceOrigins.seal(parsed, index_budget)
    source_seal.should be_a(AdamasV2::ProjectSourceOriginsSealed)
    origins = source_seal.as(AdamasV2::ProjectSourceOriginsSealed).origins
    functions = AdamasV2::ProjectFunctionInventory.build(origins)
    scalar_budget = AdamasV2::ScalarCompileBudget.new
    methods = AdamasV2::ProjectNominalStaticMethodInventory.build(origins, index_budget, scalar_budget)
    lowering = AdamasV2::ProjectScalarProgramLowerer.new(
      origins,
      functions,
      origins.root_origin,
      nominal_method_inventory: methods
    ).lower(scalar_budget)
    lowering.success?.should be_true, lowering.unavailable.try(&.diagnostic.message)
    reachable = lowering.program.not_nil!.reachable_nominal_methods(scalar_budget)
    reachable_names = reachable.values.map { |entry| entry.method_record.owner_name }.sort
    reachable_names.should eq(expected_owners.sort)
    excluded_owners.each { |name| reachable_names.should_not contain(name) }
  ensure
    workspace.remove
  end
end

private def project_nominal_cross_unit_refuse(
  root_source : String,
  helper_source : String,
  expected_code : AdamasV2::NativeDiagnosticCode? = nil,
  source_fragment : String? = nil,
) : Nil
  workspace = ProjectNominalCrossUnitWorkspace.new(root_source, helper_source)
  output = workspace.absolute("native-output")
  begin
    parsed = project_nominal_cross_unit_parse(workspace)
    parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
    parsed.sources.units.size.should eq(2)
    result = AdamasV2::NativeSliceCompiler.new(PROJECT_NOMINAL_CROSS_UNIT_MANIFEST).compile(
      parsed,
      output,
      PROJECT_NOMINAL_CROSS_UNIT_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    diagnostic = result.diagnostic.not_nil!
    if code = expected_code
      diagnostic.code.should eq(code)
    end
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    span = diagnostic.range.as(AdamasV2::SourceSpan)
    owners = parsed.sources.units.values
    source_owner = owners.find do |unit|
      begin
        span.validate_for!(unit.revision)
        true
      rescue ArgumentError
        false
      end
    end.not_nil!
    span.validate_for!(source_owner.revision)
    if fragment = source_fragment
      project_nominal_cross_unit_text(source_owner.revision, span).should contain(fragment)
    else
      span.end_byte.should be > span.start_byte
    end
    project_nominal_cross_unit_no_artifacts(workspace, output)
  ensure
    workspace.remove
  end
end

private def project_nominal_cross_unit_parse_refuse(
  helper_source : String,
  source_fragment : String,
) : Nil
  workspace = ProjectNominalCrossUnitWorkspace.new(
    "require \"./lib/candidate\"\nCounter.answer(41)\n",
    helper_source,
  )
  output = workspace.absolute("native-output")
  begin
    parsed = project_nominal_cross_unit_parse(workspace)
    parsed.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    parsed.sources.units.size.should eq(2)
    helper_unit = parsed.sources.units.values.find do |unit|
      String.new(unit.revision.bytes) == helper_source
    end.not_nil!
    helper_parse = parsed.parses[helper_unit.key]
    helper_parse.status.should eq(AdamasV2::ParseStatus::Unsupported)
    helper_parse.tree.should be_nil
    issue = helper_parse.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.range.should be_a(AdamasV2::SourceSpan)
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(helper_unit.revision)
    project_nominal_cross_unit_text(helper_unit.revision, span).should contain(source_fragment)
    project_nominal_cross_unit_no_artifacts(workspace, output)
  ensure
    workspace.remove
  end
end

private def project_nominal_cross_unit_root_parse_refuse(
  root_source : String,
  helper_source : String,
  source_fragment : String,
) : Nil
  workspace = ProjectNominalCrossUnitWorkspace.new(root_source, helper_source)
  output = workspace.absolute("native-output")
  begin
    parsed = project_nominal_cross_unit_parse(workspace)
    parsed.readiness.should eq(AdamasV2::CompileReadiness::NotReady)
    parsed.sources.units.size.should eq(1)
    root_key = parsed.sources.root
    root_unit = parsed.sources.units[root_key]
    root_parse = parsed.parses[root_key]
    root_parse.status.should eq(AdamasV2::ParseStatus::Unsupported)
    root_parse.tree.should be_nil
    issue = root_parse.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.range.should be_a(AdamasV2::SourceSpan)
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(root_unit.revision)
    project_nominal_cross_unit_text(root_unit.revision, span).should contain(source_fragment)
    project_nominal_cross_unit_no_artifacts(workspace, output)
  ensure
    workspace.remove
  end
end

describe AdamasV2::NativeSliceCompiler do
  it "executes a later source owner when it is the only reachable nominal method" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\nOffset.answer(0)\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\nclass Offset\n  def self.answer(value : Int32) : Int32\n    value * 2 + 1\n  end\nend\n",
      1
    )
  end

  it "executes Counter.answer from its exact helper body as VALUE 42" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n",
      42
    )
  end

  it "executes one explicitly typed Int32 parameter across units as VALUE 42" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\nCounter.answer(41)\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\n",
      42
    )
  end

  it "executes a forward same-unit helper-method call and reaches both methods" do
    root_source = "require \"./lib/candidate\"\nCaller.run(41)\n"
    helper_source = "class Caller\n  def self.run(value : Int32) : Int32\n    Callee.bump(value)\n  end\nend\nclass Callee\n  def self.bump(value : Int32) : Int32\n    value + 1\n  end\nend\n"
    workspace = ProjectNominalCrossUnitWorkspace.new(root_source, helper_source)
    output = workspace.absolute("native-output")
    begin
      parsed = project_nominal_cross_unit_parse(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.sources.units.size.should eq(2)

      result = AdamasV2::NativeSliceCompiler.new(PROJECT_NOMINAL_CROSS_UNIT_MANIFEST).compile(
        parsed,
        output,
        PROJECT_NOMINAL_CROSS_UNIT_TARGET,
        "debug",
        true
      )
      unless result.success?
        project_nominal_cross_unit_no_artifacts(workspace, output)
      end
      result.success?.should be_true, result.diagnostic.try(&.message)
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
      stdout.to_s.should eq("VALUE 42\n")
      stderr.to_s.should eq("")

      index_budget = AdamasV2::ProjectNominalIndexBudget.new(
        max_units: 2,
        max_nodes: 20_000_i64,
        max_require_edges: 1_i64,
        max_events: 20_000_i64,
        max_unit_depth: 1,
        max_ast_depth: 256,
        max_total_source_bytes: 65_536_i64
      )
      source_seal = AdamasV2::ProjectSourceOrigins.seal(parsed, index_budget)
      source_seal.should be_a(AdamasV2::ProjectSourceOriginsSealed)
      origins = source_seal.as(AdamasV2::ProjectSourceOriginsSealed).origins
      functions = AdamasV2::ProjectFunctionInventory.build(origins)
      scalar_budget = AdamasV2::ScalarCompileBudget.new
      methods = AdamasV2::ProjectNominalStaticMethodInventory.build(
        origins,
        index_budget,
        scalar_budget
      )
      lowering = AdamasV2::ProjectScalarProgramLowerer.new(
        origins,
        functions,
        origins.root_origin,
        nominal_method_inventory: methods
      ).lower(scalar_budget)
      lowering.success?.should be_true, lowering.unavailable.try(&.diagnostic.message)
      program = lowering.program.not_nil!
      reachable = program.reachable_nominal_methods(scalar_budget)
      reachable.size.should eq(2)
      reachable.values.map { |entry| entry.method_record.owner_name }.sort.should eq(["Callee", "Caller"])
    ensure
      workspace.remove
    end
  end

  it "executes a zero-argument forward edge through three methods and excludes an unused owner" do
    project_nominal_cross_unit_execute_and_check_reachable(
      "require \"./lib/candidate\"\nCaller.run()\n",
      "class Caller\n  def self.run : Int32\n    Callee.answer()\n  end\nend\nclass Callee\n  def self.answer : Int32\n    Tail.bump(41)\n  end\nend\nclass Tail\n  def self.bump(value : Int32) : Int32\n    value + 5\n  end\nend\nclass Unused\n  def self.answer(value : Int32) : Int32\n    value + 100\n  end\nend\n",
      46,
      ["Caller", "Callee", "Tail"],
      ["Unused"],
    )
  end

  it "executes same-named typed methods from two exact helper owners as VALUE 43" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\nCounter.answer(41) + Offset.answer(0)\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\nclass Offset\n  def self.answer(value : Int32) : Int32\n    value * 2 + 1\n  end\nend\n",
      43
    )
  end

  it "executes three same-named typed methods without a two-owner cap as VALUE 46" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\nCounter.answer(41) + Offset.answer(0) + Scale.answer(1)\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\nclass Offset\n  def self.answer(value : Int32) : Int32\n    value * 2 + 1\n  end\nend\nclass Scale\n  def self.answer(value : Int32) : Int32\n    value * 3\n  end\nend\n",
      46
    )
  end

  it "allows zero- and one-parameter owners in the same source-ordered project" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\nCounter.answer() + Offset.answer(0)\n",
      "class Counter\n  def self.answer : Int32\n    42\n  end\nend\nclass Offset\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\n",
      43
    )
  end

  it "lowers one local arithmetic argument through the same canonical Int32 parameter" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\ninput = 40\nCounter.answer(input + 1)\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\n",
      42
    )
  end

  it "resolves an existing root helper call used as the nominal method argument" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\ndef increment(value : Int32) : Int32\n  value + 1\nend\nCounter.answer(increment(40))\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\n",
      42
    )
  end

  it "executes a distinct renamed owner and arithmetic body as VALUE 43" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\nAccumulator.total()\n",
      "class Accumulator\n  def self.total : Int32\n    50 - 7\n  end\nend\n",
      43
    )
  end

  it "executes the existing scalar statement sequence from its source body as VALUE 44" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\nSequenceProbe.answer()\n",
      "class SequenceProbe\n  def self.answer : Int32\n    value = 41\n    value + 3\n  end\nend\n",
      44
    )
  end

  it "preserves the existing two-unit free-function VALUE 42 control" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\nincrement(41)\n",
      "def increment(value : Int32) : Int32\n  value + 1\nend\n",
      42
    )
  end

  it "combines the free-function and project-method lanes in one root expression as VALUE 84" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\nincrement(41) + Counter.answer()\n",
      "def increment(value : Int32) : Int32\n  value + 1\nend\nclass Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n",
      84
    )
  end

  it "uses emitted function count after an unused sparse function slot in mixed VALUE 84 transport" do
    project_nominal_cross_unit_execute(
      "require \"./lib/candidate\"\nincrement(41) + Counter.answer()\n",
      "def unused(value : Int32) : Int32\n  value + 2\nend\ndef increment(value : Int32) : Int32\n  value + 1\nend\nclass Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n",
      84
    )
  end

  it "refuses a zero-argument call against a one-parameter source method before native publication" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\n",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
      "answer"
    )
  end

  it "refuses two positional arguments against the one-Int32 method before native publication" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer(40, 2)\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\n",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
      "answer"
    )
  end

  it "parses a named argument and refuses unsupported native lowering before publication" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer(value: 41)\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\n",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax
    )
  end

  it "refuses a Bool call argument for the authenticated Int32 parameter before publication" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer(true)\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\n",
      AdamasV2::NativeDiagnosticCode::InvalidType,
      "true"
    )
  end

  it "keeps an explicitly typed Bool method parameter outside the Int32 slice" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer(true)\n",
      "class Counter\n  def self.answer(value : Bool) : Int32\n    42\n  end\nend\n",
      AdamasV2::NativeDiagnosticCode::InvalidType,
      "Bool"
    )
  end

  it "admits receiver untyped and defaulted formals to semantics but refuses native output" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer(41)\n",
      "class Counter\n  def self.answer(value) : Int32\n    42\n  end\nend\n",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
      "value"
    )
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer(41)\n",
      "class Counter\n  def self.answer(value : Int32 = 41) : Int32\n    value\n  end\nend\n",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
      "="
    )
  end

  it "admits receiver named splats in the syntax tree but refuses native output" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer(7)\n",
      "class Counter\n  def self.answer(*value : Int32) : Int32\n    42\n  end\nend\n",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
      "*value"
    )
  end

  it "keeps free-function calls from helper bodies outside the nominal helper-call lane" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "def increment(value : Int32) : Int32\n  value + 1\nend\nclass Counter\n  def self.answer : Int32\n    increment(41)\n  end\nend\n",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
      "increment"
    )
  end

  it "refuses a cycle in unreachable helpers at an actual cycle call edge" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCaller.run()\n",
      "class Caller\n  def self.run : Int32\n    42\n  end\nend\nclass CycleA\n  def self.step : Int32\n    CycleB.step()\n    Tail.answer()\n  end\nend\nclass CycleB\n  def self.step : Int32\n    CycleA.step()\n  end\nend\nclass Tail\n  def self.answer : Int32\n    7\n  end\nend\n",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
      "CycleA.step()"
    )
  end

  it "refuses a same-name reopened contribution before selecting a helper method" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nclass Counter\nend\nCounter.answer()\n",
      "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n",
      source_fragment: "Counter"
    )
  end

  it "refuses nested classes and generic class owners" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "module Outer\n  class Counter\n    def self.answer : Int32\n      40 + 2\n    end\n  end\nend\n",
      source_fragment: "Counter"
    )
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "class Counter(T)\n  def self.answer : Int32\n    40 + 2\n  end\nend\n",
      source_fragment: "Counter"
    )
  end

  it "refuses duplicate same-name methods instead of silently choosing one body" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\n  def self.answer : Int32\n    70 + 1\n  end\nend\n",
      source_fragment: "answer"
    )
  end

  it "refuses two distinct direct methods in one owner instead of selecting by name" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "class Counter\n  def self.answer : Int32\n    42\n  end\n  def self.other : Int32\n    1\n  end\nend\n",
      source_fragment: "other"
    )
  end

  it "refuses a later invalid owner without publishing a valid prefix" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer(41) + Offset.answer(0)\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\nclass Offset\n  def self.answer(value : Int32) : Int32\n    value * 2 + 1\n  end\nend\nclass InvalidLater\n  def self.answer(value : Bool) : Int32\n    7\n  end\nend\n",
      AdamasV2::NativeDiagnosticCode::InvalidType,
      "Bool"
    )
  end

  it "does not accept an Int32 annotation when the independently lowered body is Bool" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "class Counter\n  def self.answer : Int32\n    true\n  end\nend\n",
      AdamasV2::NativeDiagnosticCode::InvalidType,
      "true"
    )
  end

  it "parses receiver-qualified typed locals while native compilation refuses them" do
    helper_source = "class Counter\n  def self.answer : Int32\n    value : Int32 = 41\n    value + 3\n  end\nend\n"
    workspace = ProjectNominalCrossUnitWorkspace.new(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      helper_source
    )
    output = workspace.absolute("native-output")
    begin
      parsed = project_nominal_cross_unit_parse(workspace)
      parsed.sources.units.size.should eq(2)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)

      root_parse = parsed.parses[parsed.sources.root]
      root_parse.status.should eq(AdamasV2::ParseStatus::Complete)
      helper_unit = parsed.sources.units.values.find do |unit|
        String.new(unit.revision.bytes) == helper_source
      end.not_nil!
      helper_parse = parsed.parses[helper_unit.key]
      helper_parse.status.should eq(AdamasV2::ParseStatus::Complete), helper_parse.issue.try(&.message)
      helper_tree = helper_parse.tree.not_nil!
      declaration = helper_tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
      declaration.children.size.should eq(3)
      target, type, initializer = declaration.children.map { |reference| helper_tree.resolve(reference) }
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("value")
      type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      initializer.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      initializer.value.should eq("41")
      later_read = helper_tree.nodes.find do |node|
        node.kind.var? && node.name == "value" && node.span.start_byte >= declaration.span.end_byte
      end.not_nil!
      project_nominal_cross_unit_text(helper_unit.revision, later_read.span).should eq("value")

      result = AdamasV2::NativeSliceCompiler.new(PROJECT_NOMINAL_CROSS_UNIT_MANIFEST).compile(
        parsed,
        output,
        PROJECT_NOMINAL_CROSS_UNIT_TARGET,
        "debug",
        true
      )
      result.success?.should be_false
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.validate_for!(helper_unit.revision)
      span.start_byte.should eq(declaration.span.start_byte)
      span.end_byte.should eq(declaration.span.end_byte)
      project_nominal_cross_unit_text(helper_unit.revision, span).should eq("value : Int32 = 41")

      project_nominal_cross_unit_no_artifacts(workspace, output)
    ensure
      workspace.remove
    end
  end

  it "does not resolve a root receiver from a different source-owned class" do
    project_nominal_cross_unit_refuse(
      "require \"./lib/candidate\"\nOther.answer()\n",
      "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n",
      source_fragment: "Other.answer()"
    )
  end
end
