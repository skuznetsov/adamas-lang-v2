# Project source-ordered raw call-site facts.
require "spec"
require "random/secure"
require "../../src/adamas_v2"

private class ProjectDeclarationCallSitesSpecWorkspace
  getter root : String
  @owned : Bool = false
  @created_files : Array(String) = [] of String

  def initialize
    parent = File.realpath(Dir.tempdir)
    @root = ""
    32.times do
      candidate = File.join(parent, "adamas-v2-project-declaration-call-sites-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = File.realpath(candidate)
        @owned = true
        break
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive call-site fixture directory") unless @owned
  end

  def write(name : String, source : String) : Nil
    unless ["root.cr", "child.cr"].includes?(name)
      raise ArgumentError.new("fixture name is outside the owned workspace")
    end
    unless @owned && !File.symlink?(@root) && Dir.exists?(@root)
      raise ArgumentError.new("fixture workspace is not owned")
    end
    @created_files << name unless @created_files.includes?(name)
    File.write(File.join(@root, name), source)
  end

  def path(name : String) : String
    unless ["root.cr", "child.cr"].includes?(name)
      raise ArgumentError.new("fixture name is outside the owned workspace")
    end
    File.expand_path(name, @root)
  end

  def remove : Nil
    return unless @owned
    if File.symlink?(@root) || !Dir.exists?(@root)
      raise IO::Error.new("owned call-site fixture directory changed identity")
    end
    @created_files.each do |name|
      path = File.join(@root, name)
      if File.symlink?(path) || File.file?(path)
        File.delete(path)
      elsif File.exists?(path)
        raise IO::Error.new("unexpected entry in owned call-site fixture directory")
      end
    end
    Dir.delete(@root)
    @owned = false
  end
end

private def project_declaration_call_sites_capture(workspace : ProjectDeclarationCallSitesSpecWorkspace) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-declaration-call-sites-spec",
    resolution_root_id: "project-declaration-call-sites-spec-root"
  )
  session_budget = AdamasV2::CompileSessionBudget.new(
    max_units: 4,
    max_require_edges: 4_i64,
    max_dependency_depth: 2,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 32_768_i64,
    parse_budget: AdamasV2::ParseBudget.new(max_nesting: 32, max_nodes: 4_000, max_ast_depth: 128)
  )
  AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: session_budget
  ).run(root_path: workspace.path("root.cr"))
end

private def project_declaration_call_sites_budget(max_events : Int64 = 4_000_i64) : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 4,
    max_nodes: 4_000_i64,
    max_require_edges: 4_i64,
    max_events: max_events,
    max_unit_depth: 2,
    max_ast_depth: 128,
    max_total_source_bytes: 32_768_i64
  )
end

private def project_declaration_call_sites_snapshot(
  parsed : AdamasV2::ParsedSourceSnapshot,
  max_events : Int64 = 4_000_i64,
) : AdamasV2::ProjectHirSourceSnapshot
  captured = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, project_declaration_call_sites_budget(max_events))
  captured.should be_a(AdamasV2::ProjectHirSourceSnapshot)
  captured.as(AdamasV2::ProjectHirSourceSnapshot)
end

private def project_declaration_call_sites_inventory(
  snapshot : AdamasV2::ProjectHirSourceSnapshot,
) : AdamasV2::ProjectDeclarationInventory
  AdamasV2::ProjectDeclarationInventory.from_snapshot(snapshot)
end

describe "ProjectDeclarationCallSite source facts" do
  it "replays raw ordered call children and wrapper facts through required units without consuming legacy event budget" do
    workspace = ProjectDeclarationCallSitesSpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        alias RootSemanticAlias = Int32
        Ops.before(1)
        require "./child"
        Ops.after(3)
        configure do
          1
        end
        class Calls
          property item : Int32
          def run(left : Int32, right : Int32) : Int32
            Ops.in_method(left)
            left + right
          end
          def with_block
            perform do
              1
            end
          end
        end
        def root_runner(value : Int32) : Int32
          Ops.from_root(value)
          value
        end
        CR
      workspace.write("child.cr", "Child.from_required_unit(2)\n")

      parsed = project_declaration_call_sites_capture(workspace)
      parsed.parses.values.each { |result| result.status.should eq(AdamasV2::ParseStatus::Complete) }
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      snapshot = project_declaration_call_sites_snapshot(parsed, 2_i64)
      inventory = project_declaration_call_sites_inventory(snapshot)
      sites = inventory.call_sites
      root_key = parsed.sources.root
      child_key = parsed.sources.units.keys.find { |key| key != root_key }.not_nil!
      root_tree = snapshot.tree_for(root_key)
      child_tree = snapshot.tree_for(child_key)

      # Root calls remain conservative Unknown barriers; the facts do not claim
      # runtime/macro disposition or upgrade raw Partial coverage.
      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      declaration_sites = sites.select(&.scope.declaration_scope?)
      declaration_sites.size.should eq(5)
      hook_unknowns = inventory.unknowns.select do |unknown|
        unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook
      end
      hook_unknowns.size.should eq(declaration_sites.size)
      unsupported_unknowns = inventory.unknowns.select do |unknown|
        unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax
      end
      unsupported_unknowns.size.should eq(2)
      unsupported_kinds = unsupported_unknowns.map { |unknown| snapshot.resolve(unknown.node).kind.to_s }.sort
      unsupported_kinds.should eq(["TypeAlias", "TypeDeclaration"])
      inventory.unknowns.size.should eq(declaration_sites.size + 2)
      declaration_sites.each do |site|
        site.hook_barrier.should_not be_nil
        site.hook_barrier.not_nil!.source_ref.should eq(site.invocation.source_ref)
        site.hook_barrier_reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook)
        inventory.unknowns.count do |unknown|
          unknown.node.source_ref == site.invocation.source_ref &&
            unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook
        end.should eq(1)
      end

      before = sites.find { |site| site.name == "before" }.not_nil!
      child = sites.find { |site| site.name == "from_required_unit" }.not_nil!
      after = sites.find { |site| site.name == "after" }.not_nil!
      before.source_ref.unit_key.should eq(root_key)
      child.source_ref.unit_key.should eq(child_key)
      after.source_ref.unit_key.should eq(root_key)
      before.project_source_capture_event_ordinal.should be < child.project_source_capture_event_ordinal
      child.project_source_capture_event_ordinal.should be < after.project_source_capture_event_ordinal
      # The newly admitted root TypeAlias is retained as an Unknown capture
      # event before this call, without changing the legacy nominal event set.
      before.source_capture_event_ordinal.should eq(1)
      child.source_capture_event_ordinal.should eq(0)
      after.source_capture_event_ordinal.should eq(3)

      wrapper_sites = sites.select(&.invocation_kind.call_with_block?)
      wrapper_sites.map { |site| site.name.not_nil! }.should eq(["configure", "perform"])
      wrapper_sites.each do |site|
        invocation = snapshot.resolve(site.invocation)
        call = snapshot.resolve(site.call)
        block = snapshot.resolve(site.block.not_nil!)
        invocation.kind.call_with_block?.should be_true
        invocation.children.should eq([call.ref, block.ref])
        site.hook_barrier_reason.should eq(site.scope.declaration_scope? ? AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook : nil)
        # The wrapper is one invocation fact; the child Call is not duplicated.
        sites.count { |candidate| candidate.call.source_ref == site.call.source_ref }.should eq(1)
      end

      method_event = inventory.events.find { |event| event.name == "run" }.not_nil!
      nested = sites.find { |site| site.name == "in_method" }.not_nil!
      nested.scope.should eq(AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan)
      nested.hook_barrier.should be_nil
      nested.enclosing_callable.not_nil!.source_ref.should eq(method_event.declaration.source_ref)
      nested.enclosing_callable_category.should eq(AdamasV2::ProjectDeclarationCallableOwnerCategory::Nominal)
      nested.lexical_owner.not_nil!.source_ref.should eq(method_event.lexical_owner.not_nil!.source_ref)
      nested.lexical_owner_namespace.should eq(method_event.lexical_owner_namespace)

      root_callable = inventory.events.find { |event| event.name == "root_runner" }.not_nil!
      root_callable.syntax_kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
      root_site = sites.find { |site| site.name == "from_root" }.not_nil!
      root_site.scope.should eq(AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan)
      root_site.enclosing_callable.not_nil!.source_ref.should eq(root_callable.declaration.source_ref)
      root_site.enclosing_callable_category.should eq(AdamasV2::ProjectDeclarationCallableOwnerCategory::Root)
      root_site.lexical_owner.should be_nil
      root_site.lexical_owner_namespace.should eq(snapshot.nominal_index.root_namespace_ref)
      root_site.hook_barrier.should be_nil
      inventory.unknowns.count { |unknown| unknown.node.source_ref == root_site.invocation.source_ref }.should eq(0)
      root_site.source_ref.unit_key.should eq(root_key)
      root_site.project_source_capture_event_ordinal.should be > after.project_source_capture_event_ordinal
      root_call_node = root_tree.resolve(root_site.call.source_ref.node_ref)
      root_site.call_children.map(&.source_ref.node_ref).should eq(root_call_node.children)
      root_site.call_children.each do |handle|
        handle.source_ref.unit_key.should eq(root_key)
        snapshot.resolve(handle)
      end

      operator = sites.find { |site| site.call_form == AdamasV2::CallForm::Operator }.not_nil!
      operator.name.should eq("+")
      operator_children = operator.call_children
      operator_children.map { |handle| snapshot.resolve(handle).name }.should eq(["left", "right"])
      operator_node = root_tree.resolve(operator.call.source_ref.node_ref)
      operator_children.map(&.source_ref.node_ref).should eq(operator_node.children)
      operator.scope.should eq(AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan)

      property = sites.find { |site| site.call_form == AdamasV2::CallForm::NominalProperty }.not_nil!
      property.name.should eq("property")
      property_children = property.call_children
      property_node = root_tree.resolve(property.call.source_ref.node_ref)
      property_children.map(&.source_ref.node_ref).should eq(property_node.children)
      property_children.size.should eq(1)
      snapshot.resolve(property_children.first).kind.type_declaration?.should be_true

      mutable_sites = inventory.call_sites
      mutable_sites.clear
      inventory.call_sites.size.should eq(sites.size)
      mutable_children = operator.call_children
      mutable_children.clear
      operator.call_children.size.should eq(2)

      raw_source_sites = snapshot.nominal_index.source_call_sites
      raw_source_sites.size.should eq(sites.size)
      raw_operator = raw_source_sites.find { |site| site.call_form == AdamasV2::CallForm::Operator }.not_nil!
      raw_children = raw_operator.call_child_refs
      raw_children.size.should eq(2)
      raw_children.clear
      raw_operator.call_child_refs.size.should eq(2)
      raw_source_sites.clear
      snapshot.nominal_index.source_call_sites.size.should eq(sites.size)

      # Source-call facts do not consume the legacy nominal event budget.
      snapshot.nominal_index.events.size.should eq(1)
      limited = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, project_declaration_call_sites_budget(1_i64))
      limited.should be_a(AdamasV2::ProjectHirRejected)
      limited.as(AdamasV2::ProjectHirRejected).code.should eq("NominalIndexUnavailable")
    ensure
      workspace.remove
    end
  end

  it "keeps valued EnumMember initializers opaque to call-site inventory" do
    workspace = ProjectDeclarationCallSitesSpecWorkspace.new
    begin
      workspace.write("root.cr", "enum Values\n  Ready = make_value(1)\nend\nvisible_call()\n")
      parsed = project_declaration_call_sites_capture(workspace)
      parsed.parses.values.each { |result| result.status.should eq(AdamasV2::ParseStatus::Complete) }
      snapshot = project_declaration_call_sites_snapshot(parsed)
      inventory = project_declaration_call_sites_inventory(snapshot)
      root_key = parsed.sources.root
      tree = snapshot.tree_for(root_key)

      member = tree.nodes.find { |node| node.kind.enum_member? && node.name == "Ready" }.not_nil!
      member.children.size.should eq(1)
      initializer = tree.resolve(member.children.first)
      initializer.kind.call?.should be_true
      initializer.name.should eq("make_value")

      enum_unknowns = inventory.unknowns.select do |unknown|
        snapshot.resolve(unknown.node).kind.enum_member?
      end
      enum_unknowns.size.should eq(1)
      enum_unknowns.first.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax)
      inventory.call_sites.map { |site| site.name.not_nil! }.should eq(["visible_call"])
    ensure
      workspace.remove
    end
  end

  it "rejects foreign and stale call-site handles at consumption" do
    workspace = ProjectDeclarationCallSitesSpecWorkspace.new
    begin
      workspace.write("root.cr", "Ops.read(1)\n")
      parsed_a = project_declaration_call_sites_capture(workspace)
      snapshot_a = project_declaration_call_sites_snapshot(parsed_a)
      call_site = project_declaration_call_sites_inventory(snapshot_a).call_sites.first
      snapshot_copy = project_declaration_call_sites_snapshot(parsed_a)
      expect_raises(ArgumentError) { snapshot_copy.resolve(call_site.call) }

      workspace.write("root.cr", "Ops.read(2)\n")
      parsed_b = project_declaration_call_sites_capture(workspace)
      snapshot_b = project_declaration_call_sites_snapshot(parsed_b)
      expect_raises(ArgumentError) { snapshot_b.resolve(call_site.call) }
    ensure
      workspace.remove
    end
  end
end
