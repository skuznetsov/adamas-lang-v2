require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"

private class TypeOfInventoryWorkspace
  getter root : String
  @created : Bool = false

  def initialize
    @root = ""
    parent = File.realpath(Dir.tempdir)
    32.times do
      candidate = File.join(parent, "adamas-v2-typeof-inventory-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = File.realpath(candidate)
        @created = true
        return
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive TypeOf inventory fixture directory")
  end

  def root_path : String
    File.expand_path("root.cr", @root)
  end

  def write(source : String) : Nil
    raise ArgumentError.new("TypeOf inventory fixture is not owned") unless @created && !File.symlink?(@root)
    File.write(root_path, source)
  end

  def remove : Nil
    return unless @created
    raise IO::Error.new("TypeOf inventory fixture identity changed") if File.symlink?(@root) || !Dir.exists?(@root)
    path = root_path
    File.delete(path) if File.file?(path) && !File.symlink?(path)
    Dir.delete(@root)
    @created = false
  end
end

describe "TypeOf declaration inventory barrier" do
  it "keeps whole TypeOf nodes opaque in assignments and control while retaining neighboring calls" do
    workspace = TypeOfInventoryWorkspace.new
    begin
      workspace.write(<<-CR)
        def visible
          metadata = typeof(hidden_call(1), hidden_other(2))
          if true
            nested = typeof(control_payload_call())
          end
          array_buffer : UInt8[typeof(array_size_call())] = nil
          visible_call(3)
        end
      CR
      provider = AdamasV2::FileSourceProvider.new(
        project_root: workspace.root,
        workspace_id: "typeof-inventory-spec",
        resolution_root_id: "typeof-inventory-spec-root"
      )
      parsed = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
        budget: AdamasV2::CompileSessionBudget.new(
          max_units: 1,
          max_require_edges: 1_i64,
          max_dependency_depth: 1,
          max_file_bytes: 16_384_i64,
          max_aggregate_bytes: 16_384_i64,
          parse_budget: AdamasV2::ParseBudget.new(max_nesting: 32, max_nodes: 4_000, max_ast_depth: 128)
        )
      ).run(root_path: workspace.root_path)

      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.parses.values.each { |result| result.status.should eq(AdamasV2::ParseStatus::Complete) }
      snapshot = AdamasV2::ProjectHirSourceSnapshot.capture(
        parsed,
        AdamasV2::ProjectNominalIndexBudget.new(
          max_units: 1,
          max_nodes: 4_000_i64,
          max_require_edges: 1_i64,
          max_events: 4_000_i64,
          max_unit_depth: 1,
          max_ast_depth: 128,
          max_total_source_bytes: 16_384_i64
        )
      ).as(AdamasV2::ProjectHirSourceSnapshot)
      inventory = AdamasV2::ProjectDeclarationInventory.from_snapshot(snapshot)
      tree = snapshot.tree_for(parsed.sources.root)

      wrappers = tree.nodes.select { |node| node.kind.to_s == "TypeOf" }
      wrappers.size.should eq(3)
      array_size = wrappers.find do |node|
        source = tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i]
        String.new(source).starts_with?("typeof(array_size_call())")
      end.not_nil!
      array_owner = tree.nodes.find do |node|
        node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType && node.children.includes?(array_size.ref)
      end.not_nil!
      array_owner.children.size.should eq(2)
      tree.resolve(array_owner.children.last).ref.should eq(array_size.ref)
      payload_calls = tree.nodes.select do |node|
        node.kind.call? && node.name.try do |name|
          name.in?("hidden_call", "hidden_other", "control_payload_call", "array_size_call")
        end == true
      end
      payload_calls.size.should eq(4)

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      unsupported = inventory.unknowns.select(&.reason.unsupported_declaration_syntax?)
      unsupported.size.should eq(3)
      unknown_nodes = unsupported.map { |unknown| tree.resolve(unknown.node.source_ref.node_ref) }
      unknown_nodes.all? { |node| node.kind.to_s == "TypeOf" }.should be_true
      inventory.unknowns.any? do |unknown|
        unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::UnvisitedDeclarationSyntax
      end.should be_false

      inventory.events.map(&.name).should eq(["visible"])
      inventory.call_sites.map(&.name).should eq(["visible_call"])
    ensure
      workspace.remove
    end
  end
end
