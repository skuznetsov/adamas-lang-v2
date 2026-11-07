require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"

private class AnnotationInventoryWorkspace
  getter root : String
  @created : Bool = false

  def initialize
    @root = ""
    parent = File.realpath(Dir.tempdir)
    32.times do
      candidate = File.join(parent, "adamas-v2-annotation-inventory-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = File.realpath(candidate)
        @created = true
        return
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive annotation inventory fixture directory")
  end

  def root_path : String
    File.expand_path("root.cr", @root)
  end

  def write(source : String) : Nil
    raise ArgumentError.new("annotation inventory fixture is not owned") unless @created && !File.symlink?(@root)
    File.write(root_path, source)
  end

  def remove : Nil
    return unless @created
    raise IO::Error.new("annotation inventory fixture identity changed") if File.symlink?(@root) || !Dir.exists?(@root)
    path = root_path
    File.delete(path) if File.file?(path) && !File.symlink?(path)
    Dir.delete(@root)
    @created = false
  end
end

describe "annotation declaration inventory barrier" do
  it "keeps whole annotations opaque while retaining following runtime calls" do
    workspace = AnnotationInventoryWorkspace.new
    begin
      workspace.write(<<-CR)
        def visible
          metadata = @[Meta(positional_call(1), enabled: named_value_call())]
          ordinary_call(2)
          if true
            nested = @[ConditionalMeta(control_payload_call())]
          end
        end

        annotation Hidden::Marker
        end

        enum AnnotatedOptions
          @[EnumMeta(enum_payload_call(3))]
          Choice = 1
        end
        enum_followup_call()
      CR
      provider = AdamasV2::FileSourceProvider.new(
        project_root: workspace.root,
        workspace_id: "annotation-inventory-spec",
        resolution_root_id: "annotation-inventory-spec-root"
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

      annotation_calls = tree.nodes.select do |node|
        node.kind.call? && node.name.try { |name| name.in?("positional_call", "named_value_call", "control_payload_call", "enum_payload_call") } == true
      end
      annotation_calls.size.should eq(4)
      tree.nodes.count(&.kind.annotation?).should eq(3)

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      unknowns = inventory.unknowns
      unsupported = unknowns.select(&.reason.unsupported_declaration_syntax?)
      unsupported.size.should eq(5)
      unknown_nodes = unsupported.map { |unknown| tree.resolve(unknown.node.source_ref.node_ref) }
      unknown_nodes.count(&.kind.annotation?).should eq(3)
      unknown_nodes.count(&.kind.annotation_def?).should eq(1)
      unknown_nodes.count(&.kind.enum_member?).should eq(1)

      inventory.events.map(&.name).should eq(["visible", "AnnotatedOptions"])
      inventory.call_sites.map(&.name).should eq(["ordinary_call", "enum_followup_call"])
      inventory.call_sites.map(&.name).should_not contain("enum_payload_call")
    ensure
      workspace.remove
    end
  end
end
