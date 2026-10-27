require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"

private class NominalPlainAssignmentRhsInventoryWorkspace
  getter root : String
  @root : String = ""
  @owned : Bool = false
  @created_file : Bool = false

  def initialize
    parent = File.realpath(Dir.tempdir)
    32.times do
      candidate = File.join(parent, "adamas-v2-nominal-assignment-rhs-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = File.realpath(candidate)
        @owned = true
        break
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive nominal-assignment fixture directory") unless @owned
  end

  def write_root(source : String) : Nil
    unless @owned && !File.symlink?(@root) && Dir.exists?(@root)
      raise ArgumentError.new("fixture workspace is not owned")
    end
    @created_file = true
    File.write(File.join(@root, "root.cr"), source)
  end

  def root_path : String
    File.expand_path("root.cr", @root)
  end

  def remove : Nil
    return unless @owned
    if File.symlink?(@root) || !Dir.exists?(@root)
      raise IO::Error.new("owned nominal-assignment fixture directory changed identity")
    end
    path = File.join(@root, "root.cr")
    if @created_file && (File.symlink?(path) || File.file?(path))
      File.delete(path)
    elsif File.exists?(path)
      raise IO::Error.new("unexpected entry in owned nominal-assignment fixture directory")
    end
    Dir.delete(@root)
    @owned = false
  end
end

private def nominal_plain_assignment_rhs_inventory(source : String, workspace : NominalPlainAssignmentRhsInventoryWorkspace)
  workspace.write_root(source)
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "nominal-plain-assignment-rhs-inventory-spec",
    resolution_root_id: "nominal-plain-assignment-rhs-inventory-root"
  )
  session_budget = AdamasV2::CompileSessionBudget.new(
    max_units: 2,
    max_require_edges: 2_i64,
    max_dependency_depth: 1,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 16_384_i64,
    parse_budget: AdamasV2::ParseBudget.new(max_nesting: 32, max_nodes: 4_000, max_ast_depth: 128)
  )
  parsed = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: session_budget
  ).run(root_path: workspace.root_path)
  parsed.parses.values.each { |result| result.status.should eq(AdamasV2::ParseStatus::Complete) }
  parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
  parsed.diagnostic_count.should eq(0)

  nominal_budget = AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 2,
    max_nodes: 4_000_i64,
    max_require_edges: 2_i64,
    max_events: 4_000_i64,
    max_unit_depth: 1,
    max_ast_depth: 128,
    max_total_source_bytes: 16_384_i64
  )
  snapshot = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, nominal_budget).as(AdamasV2::ProjectHirSourceSnapshot)
  {parsed, snapshot, AdamasV2::ProjectDeclarationInventory.from_snapshot(snapshot)}
end

describe "nominal plain-assignment RHS inventory barrier" do
  it "keeps Assign Unknown while independently observing a nested RHS call" do
    workspace = NominalPlainAssignmentRhsInventoryWorkspace.new
    begin
      parsed, snapshot, inventory = nominal_plain_assignment_rhs_inventory(
        "class Holder\n  @value = build([1] of Int32)\nend\n",
        workspace
      )
      tree = snapshot.tree_for(parsed.sources.root)
      assignment = tree.nodes.find(&.kind.assign?).not_nil!
      assignment.children.size.should eq(2)
      tree.resolve(assignment.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
      call = tree.resolve(assignment.children.last)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.name.should eq("build")
      call.children.size.should eq(1)
      tree.resolve(call.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      assignment_unknowns = inventory.unknowns.select { |unknown| unknown.node.source_ref.node_ref == assignment.ref }
      assignment_unknowns.size.should eq(1)
      unknown = assignment_unknowns.first
      unknown.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax)
      unknown.node.source_ref.unit_key.should eq(parsed.sources.root)
      unknown.node.source_ref.source_revision.id.should eq(parsed.sources.units[parsed.sources.root].revision.id)
      inventory.events.map(&.name).should eq(["Holder"])
      inventory.events.map(&.syntax_kind).should eq([AdamasV2::SyntaxNodeKind::ClassDef])

      build_site = inventory.call_sites.find { |site| site.name == "build" }.not_nil!
      build_site.scope.should eq(AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan)
      snapshot.resolve(build_site.call).ref.should eq(call.ref)
      inventory.call_sites.size.should eq(1)
    ensure
      workspace.remove
    end
  end

  it "keeps a nominal constant call-block initializer Unknown while observing its bounded call site" do
    workspace = NominalPlainAssignmentRhsInventoryWorkspace.new
    begin
      parsed, snapshot, inventory = nominal_plain_assignment_rhs_inventory(
        "class Holder\n  private TABLE = Array(UInt8).new(size: 256) do |i|\n    i\n  end\nend\n",
        workspace
      )
      tree = snapshot.tree_for(parsed.sources.root)
      assignment = tree.nodes.find(&.kind.assign?).not_nil!
      assignment.children.size.should eq(2)
      tree.resolve(assignment.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      wrapper = tree.resolve(assignment.children.last)
      wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
      wrapper.children.size.should eq(2)
      call = tree.resolve(wrapper.children.first)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.name.should eq("new")

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      assignment_unknowns = inventory.unknowns.select { |unknown| unknown.node.source_ref.node_ref == assignment.ref }
      assignment_unknowns.size.should eq(1)
      unknown = assignment_unknowns.first
      unknown.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax)
      unknown.node.source_ref.unit_key.should eq(parsed.sources.root)
      unknown.node.source_ref.source_revision.id.should eq(parsed.sources.units[parsed.sources.root].revision.id)
      inventory.events.map(&.name).should eq(["Holder"])
      inventory.events.map(&.syntax_kind).should eq([AdamasV2::SyntaxNodeKind::ClassDef])

      call_sites = inventory.call_sites.select do |site|
        site.name == "new" && site.invocation_kind.call_with_block?
      end
      call_sites.size.should eq(1)
      call_site = call_sites.first
      call_site.scope.should eq(AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan)
      call_site.hook_barrier.should be_nil
      snapshot.resolve(call_site.invocation).ref.should eq(wrapper.ref)
      snapshot.resolve(call_site.call).ref.should eq(call.ref)
      call_site.block.should_not be_nil
      snapshot.resolve(call_site.block.not_nil!).ref.should eq(tree.resolve(wrapper.children.last).ref)
    ensure
      workspace.remove
    end
  end

  it "keeps a nominal command invocation as an Unknown while observing its call site" do
    workspace = NominalPlainAssignmentRhsInventoryWorkspace.new
    begin
      parsed, snapshot, inventory = nominal_plain_assignment_rhs_inventory(
        "class Holder\n  emit_value @hash\nend\n",
        workspace
      )
      tree = snapshot.tree_for(parsed.sources.root)
      call = tree.nodes.find { |node| node.kind.call? && node.name == "emit_value" }.not_nil!
      call.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
      call.children.size.should eq(1)
      argument = tree.resolve(call.children.first)
      argument.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
      argument.name.should eq("@hash")

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      call_unknowns = inventory.unknowns.select { |unknown| unknown.node.source_ref.node_ref == call.ref }
      call_unknowns.size.should eq(1)
      unknown = call_unknowns.first
      unknown.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook)
      unknown.node.source_ref.unit_key.should eq(parsed.sources.root)
      unknown.node.source_ref.source_revision.id.should eq(parsed.sources.units[parsed.sources.root].revision.id)
      inventory.events.map(&.name).should eq(["Holder"])
      inventory.events.map(&.syntax_kind).should eq([AdamasV2::SyntaxNodeKind::ClassDef])

      call_site = inventory.call_sites.find { |site| site.name == "emit_value" }.not_nil!
      call_site.scope.should eq(AdamasV2::ProjectDeclarationCallSiteScope::DeclarationScope)
      snapshot.resolve(call_site.call).ref.should eq(call.ref)
      inventory.call_sites.size.should eq(1)
    ensure
      workspace.remove
    end
  end

  it "records a command literal as Unknown while retaining calls in its interpolation" do
    workspace = NominalPlainAssignmentRhsInventoryWorkspace.new
    begin
      source = "class Holder\n  @command = `echo \#{nested_call()}`\nend\n"
      parsed, snapshot, inventory = nominal_plain_assignment_rhs_inventory(source, workspace)
      tree = snapshot.tree_for(parsed.sources.root)

      command = tree.nodes.find { |node| node.kind.to_s == "CommandLiteral" }.not_nil!
      nested_call = tree.nodes.find do |node|
        node.kind.call? && node.name == "nested_call" &&
          node.span.start_byte >= command.span.start_byte && node.span.end_byte <= command.span.end_byte
      end.not_nil!
      command_unknowns = inventory.unknowns.select do |unknown|
        unknown.node.source_ref.node_ref == command.ref
      end
      command_unknowns.size.should eq(1)
      command_unknowns.first.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax)

      call_site = inventory.call_sites.find { |site| site.name == "nested_call" }.not_nil!
      call_site.scope.should eq(AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan)
      call_site.hook_barrier.should be_nil
      snapshot.resolve(call_site.call).ref.should eq(nested_call.ref)
      inventory.call_sites.map(&.name).should eq(["nested_call"])
      inventory.call_sites.map(&.name).should_not contain("echo")
    ensure
      workspace.remove
    end
  end
end
