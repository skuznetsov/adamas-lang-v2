require "spec"
require "file_utils"
require "../../src/adamas_v2"

private class FrontendSingleUnitParserPortSpecWorkspace
  @@next_id = 0

  getter root : String
  @base : String

  def initialize
    @@next_id += 1
    runtime_root = ENV["TMPDIR"]? || File.join(
      Dir.current,
      ".cache/oracle/verification/compile-session/preparation/runtime"
    )
    @base = File.join(runtime_root, "parser-port-#{Process.pid}-#{@@next_id}")
    FileUtils.mkdir_p(@base)
    @base = File.realpath(@base)
    @root = File.join(@base, "project")
    FileUtils.mkdir_p(@root)
  end

  def write(path : String, source : String) : Nil
    absolute = File.join(@root, path)
    FileUtils.mkdir_p(File.dirname(absolute))
    File.write(absolute, source)
  end

  def absolute(path : String) : String
    File.expand_path(path, @root)
  end

  def remove : Nil
    FileUtils.rm_rf(@base)
  end
end

private def frontend_port_session_result(
  source : String,
  parse_budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
) : AdamasV2::ParsedSourceSnapshot
  workspace = FrontendSingleUnitParserPortSpecWorkspace.new
  begin
    workspace.write("root.cr", source)
    provider = AdamasV2::FileSourceProvider.new(
      project_root: workspace.root,
      workspace_id: "frontend-parser-port-spec",
      resolution_root_id: "frontend-parser-port-root"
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
        parse_budget: parse_budget
      )
    )
    session.run(root_path: workspace.absolute("root.cr"))
  ensure
    workspace.remove
  end
end

describe "AdamasV2::FrontendSingleUnitParserPort" do
  it "parses exact captured revisions and enables the existing local-require traversal" do
    workspace = FrontendSingleUnitParserPortSpecWorkspace.new
    begin
      workspace.write("root.cr", "require \"./unit\"\nrequire \"./unit\"\n1\n")
      workspace.write("unit.cr", "2\n")
      provider = AdamasV2::FileSourceProvider.new(
        project_root: workspace.root,
        workspace_id: "frontend-parser-port-spec",
        resolution_root_id: "frontend-parser-port-root"
      )
      budget = AdamasV2::ParseBudget.new(max_nesting: 17, max_nodes: 123, max_ast_depth: 29)
      result = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
        budget: AdamasV2::CompileSessionBudget.new(
          max_units: 8,
          max_require_edges: 16,
          max_dependency_depth: 4,
          max_file_bytes: 16_384_i64,
          max_aggregate_bytes: 65_536_i64,
          parse_budget: budget
        )
      ).run(root_path: workspace.absolute("root.cr"))

      result.sources.units.size.should eq(2)
      result.sources.local_requires.size.should eq(2)
      result.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      result.sources.units.each do |key, captured|
        parsed = result.parses[key]
        parsed.status.should eq(AdamasV2::ParseStatus::Complete)
        parsed.revision.id.should eq(captured.revision.id)
        parsed.revision.unit.should eq(captured.key)
        parsed.tree.not_nil!.revision.id.should eq(captured.revision.id)
      end
    ensure
      workspace.remove
    end
  end

  it "parses a recursive generic root definition through the parser port" do
    source = "def f(values : Array(Int32 | String))\n  values\nend\n"
    result = frontend_port_session_result(source)
    result.sources.units.size.should eq(1)
    captured = result.sources.units.values.first
    parsed = result.parses[captured.key]
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.revision.id.should eq(captured.revision.id)
    tree = parsed.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    method.children.size.should eq(2)
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    restriction = tree.resolve(parameter.children.first)
    restriction.kind.to_s.should eq("GenericType")
    tree.resolve(restriction.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  end

  it "preserves tree-free parser failures and never marks them ready" do
    cases = [
      {
        "unsupported-root-self-receiver",
        "def self.answer : Int32\n  42\nend\n",
        AdamasV2::ParseStatus::Unsupported,
        AdamasV2::ParseBudget.new,
      },
      {
        "rejected-missing-parameter-type",
        "class Probe\n  def value(x :)\n  end\nend\n",
        AdamasV2::ParseStatus::Rejected,
        AdamasV2::ParseBudget.new,
      },
      {
        "budget-exceeded-node-limit",
        "1 + 2 + 3\n",
        AdamasV2::ParseStatus::BudgetExceeded,
        AdamasV2::ParseBudget.new(max_nesting: 9, max_nodes: 2, max_ast_depth: 11),
      },
    ]

    cases.each do |label, source, expected_status, parse_budget|
      result = frontend_port_session_result(source, parse_budget)
      captured = result.sources.units.values.first
      parsed = result.parses[captured.key]

      parsed.status.should eq(expected_status), label
      parsed.tree.should be_nil, label
      parsed.root.should be_nil, label
      parsed.revision.id.should eq(captured.revision.id), label
      issue = parsed.issue.not_nil!
      diagnostic = result.diagnostics.find do |item|
        item.code == AdamasV2::CompileDiagnosticCode::ParseFailure
      end.not_nil!
      diagnostic.phase.should eq(AdamasV2::CompileDiagnosticPhase::Parse), label
      diagnostic.unit.should eq(captured.key), label
      diagnostic.revision.not_nil!.id.should eq(captured.revision.id), label
      diagnostic.message.should eq(issue.message), label
      diagnostic.range.should eq(issue.range), label
      diagnostic.range.not_nil!.validate_for!(captured.revision)
      result.readiness.should eq(AdamasV2::CompileReadiness::NotReady), label
    end
  end
end
