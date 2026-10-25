require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"

private class MacroDefinitionInventoryWorkspace
  getter root : String
  @created : Bool = false

  def initialize
    @root = ""
    parent = File.realpath(Dir.tempdir)
    32.times do
      candidate = File.join(parent, "adamas-v2-macro-inventory-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = File.realpath(candidate)
        @created = true
        return
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive macro inventory fixture directory")
  end

  def root_path : String
    File.expand_path("root.cr", @root)
  end

  def write(source : String) : Nil
    raise ArgumentError.new("macro inventory fixture is not owned") unless @created && !File.symlink?(@root)
    File.write(root_path, source)
  end

  def remove : Nil
    return unless @created
    raise IO::Error.new("macro inventory fixture identity changed") if File.symlink?(@root) || !Dir.exists?(@root)
    path = root_path
    File.delete(path) if File.file?(path) && !File.symlink?(path)
    Dir.delete(@root)
    @created = false
  end
end

describe "macro declaration inventory barrier" do
  it "marks one whole MacroDef unexpanded without inventing descendant calls or declarations" do
    workspace = MacroDefinitionInventoryWorkspace.new
    begin
      workspace.write(<<-CR)
        macro build(value)
          def generated
            generated_call(value)
          end
          {{template_call(value)}}
        end

        def visible
          visible_call(1)
        end
      CR
      provider = AdamasV2::FileSourceProvider.new(
        project_root: workspace.root,
        workspace_id: "macro-definition-inventory-spec",
        resolution_root_id: "macro-definition-inventory-spec-root"
      )
      parsed = AdamasV2::CompileSession.new(
        source_provider: provider,
        unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
        budget: AdamasV2::CompileSessionBudget.new(
          max_units: 2,
          max_require_edges: 2_i64,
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
          max_units: 2,
          max_nodes: 4_000_i64,
          max_require_edges: 2_i64,
          max_events: 4_000_i64,
          max_unit_depth: 1,
          max_ast_depth: 128,
          max_total_source_bytes: 16_384_i64
        )
      ).as(AdamasV2::ProjectHirSourceSnapshot)
      inventory = AdamasV2::ProjectDeclarationInventory.from_snapshot(snapshot)
      tree = snapshot.tree_for(parsed.sources.root)
      macro_node = tree.nodes.find(&.kind.macro_def?).not_nil!

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      inventory.unknowns.size.should eq(1)
      unknown = inventory.unknowns.first
      unknown.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnexpandedMacro)
      unknown.node.source_ref.node_ref.should eq(macro_node.ref)
      inventory.events.map(&.name).should eq(["visible"])
      inventory.call_sites.map(&.name).should eq(["visible_call"])
      inventory.call_sites.any? { |site| site.name.in?("generated_call", "template_call") }.should be_false
      inventory.unknowns.any? { |item| item.reason == AdamasV2::ProjectDeclarationUnknownReason::UnvisitedDeclarationSyntax }.should be_false
    ensure
      workspace.remove
    end
  end
end
