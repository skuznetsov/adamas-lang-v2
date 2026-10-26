require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"

private class ProjectCallableCandidateCatalogSpecWorkspace
  getter root : String
  @owned : Bool = false
  @created_files : Array(String) = [] of String

  def initialize
    @root = ""
    parent = File.realpath(Dir.tempdir)
    32.times do
      candidate = File.join(parent, "adamas-v2-callable-catalog-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = File.realpath(candidate)
        @owned = true
        break
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive callable catalog fixture directory") unless @owned
  end

  def write(source : String) : Nil
    unless @owned && !File.symlink?(@root) && Dir.exists?(@root)
      raise ArgumentError.new("fixture workspace is not owned")
    end
    @created_files << "root.cr" unless @created_files.includes?("root.cr")
    File.write(File.join(@root, "root.cr"), source)
  end

  def path : String
    raise ArgumentError.new("fixture workspace is not owned") unless @owned && !File.symlink?(@root) && Dir.exists?(@root)
    File.expand_path("root.cr", @root)
  end

  def remove : Nil
    return unless @owned
    if File.symlink?(@root) || !Dir.exists?(@root)
      raise IO::Error.new("owned callable catalog fixture directory changed identity")
    end
    @created_files.each do |name|
      path = File.join(@root, name)
      if File.symlink?(path) || File.file?(path)
        File.delete(path)
      elsif File.exists?(path)
        raise IO::Error.new("unexpected entry in owned callable catalog fixture directory")
      end
    end
    Dir.delete(@root)
    @owned = false
  end
end

private def project_callable_catalog_capture(
  workspace : ProjectCallableCandidateCatalogSpecWorkspace,
) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-callable-candidate-catalog-spec",
    resolution_root_id: "project-callable-candidate-catalog-spec-root"
  )
  budget = AdamasV2::CompileSessionBudget.new(
    max_units: 2,
    max_require_edges: 2_i64,
    max_dependency_depth: 1,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 32_768_i64,
    parse_budget: AdamasV2::ParseBudget.new(max_nesting: 32, max_nodes: 4_000, max_ast_depth: 128)
  )
  AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: budget
  ).run(root_path: workspace.path)
end

private def project_callable_catalog_snapshot(
  parsed : AdamasV2::ParsedSourceSnapshot,
) : AdamasV2::ProjectHirSourceSnapshot
  parsed.parses.values.each { |result| result.status.should eq(AdamasV2::ParseStatus::Complete) }
  parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
  parsed.diagnostic_count.should eq(0)
  budget = AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 2,
    max_nodes: 4_000_i64,
    max_require_edges: 2_i64,
    max_events: 4_000_i64,
    max_unit_depth: 1,
    max_ast_depth: 128,
    max_total_source_bytes: 32_768_i64
  )
  captured = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, budget)
  captured.should be_a(AdamasV2::ProjectHirSourceSnapshot)
  captured.as(AdamasV2::ProjectHirSourceSnapshot)
end

private def project_callable_catalog_source : String
  <<-CR
    def typed_root(value : Int32) : Int32
      value
    end

    def untyped_root
      1
    end

    class Echo
      def self.echo(value : ::Int32) : ::Int32
        value
      end

      def self.echo(value : ::Bool) : ::Bool
        value
      end

      def self.echo(value : ::Int32) : ::Int32
        value
      end

      def self.outer(value : ::Int32) : ::Int32
        Echo.echo(Echo.echo(value))
      end
    end

    Echo.echo(1)
    Echo.echo(Echo.echo(2))
    typed_root(4)
    untyped_root()
    missing_name()

    class Opaque
      include External
      extend External
    end

    if true
      Echo.echo(3)
    end
    CR
end

private def project_callable_catalog_forged_site(
  site : AdamasV2::ProjectDeclarationCallSite,
) : AdamasV2::ProjectDeclarationCallSite
  AdamasV2::ProjectDeclarationCallSite.new(
    site.invocation,
    site.call,
    site.block,
    site.call_children,
    site.lexical_owner,
    site.lexical_owner_namespace,
    site.enclosing_callable,
    site.enclosing_callable_category,
    site.invocation_kind,
    site.call_form,
    site.name,
    site.scope,
    site.span,
    site.call_span,
    site.name_span,
    site.source_capture_event_ordinal,
    site.project_source_capture_event_ordinal,
    site.hook_barrier,
    site.hook_barrier_reason
  )
end

describe "ProjectCallableCandidateCatalog source facts" do
  it "retains ordered same-name declarations and root, nested, and body call sites provisionally" do
    workspace = ProjectCallableCandidateCatalogSpecWorkspace.new
    begin
      workspace.write(project_callable_catalog_source)
      parsed = project_callable_catalog_capture(workspace)
      snapshot = project_callable_catalog_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      catalog = AdamasV2::ProjectCallableCandidateCatalog.from_index(index)

      inventory_sites = index.inventory.call_sites
      catalog.call_sites.map(&.source_ref).should eq(inventory_sites.map(&.source_ref))
      root_sites = catalog.call_sites.select(&.scope.declaration_scope?)
      root_sites.size.should be >= 2
      body_sites = catalog.call_sites.select(&.enclosing_callable)
      body_sites.should_not be_empty
      nested_sites = catalog.call_sites.select do |site|
        !site.scope.declaration_scope? && site.enclosing_callable.nil?
      end
      nested_sites.should_not be_empty

      selected_site = root_sites.find { |site| site.name == "echo" }.not_nil!
      query = catalog.query(selected_site)
      query.should be_a(AdamasV2::ProjectCallableCandidateCatalogProvisional)
      provisional = query.as(AdamasV2::ProjectCallableCandidateCatalogProvisional)
      provisional.call_site.same?(selected_site).should be_true
      provisional.name.should eq("echo")
      provisional.coverage_state.should eq(index.inventory.coverage_state)
      provisional.candidate_templates.size.should eq(3)

      candidates = provisional.candidate_templates
      candidates.map(&.event.name).should eq(["echo", "echo", "echo"])
      ordinals = candidates.map(&.event.project_source_capture_event_ordinal)
      ordinals.should eq(ordinals.sort)
      candidates.each do |candidate|
        candidate.declaration.same?(candidate.event.declaration).should be_true
        candidate.signature.should eq(candidate.event.signature)
        candidate.body.should_not be_nil
        snapshot.resolve(candidate.declaration).kind.method_def?.should be_true
        snapshot.resolve(candidate.body.not_nil!).kind.method_body?.should be_true
      end

      body_site = body_sites.find { |site| site.name == "echo" }.not_nil!
      body_query = catalog.query(body_site)
      body_query.should be_a(AdamasV2::ProjectCallableCandidateCatalogProvisional)
      body_query.as(AdamasV2::ProjectCallableCandidateCatalogProvisional).candidate_templates.size.should eq(3)
    ensure
      workspace.remove
    end
  end

  it "retains every opaque barrier and refuses foreign, stale, or reconstructed sites" do
    workspace = ProjectCallableCandidateCatalogSpecWorkspace.new
    foreign_workspace = ProjectCallableCandidateCatalogSpecWorkspace.new
    begin
      source = project_callable_catalog_source + "\nunless false\n  1\nend\n"
      workspace.write(source)
      foreign_workspace.write(source)
      parsed = project_callable_catalog_capture(workspace)
      snapshot = project_callable_catalog_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      catalog = AdamasV2::ProjectCallableCandidateCatalog.from_index(index)
      foreign_parsed = project_callable_catalog_capture(foreign_workspace)
      foreign_snapshot = project_callable_catalog_snapshot(foreign_parsed)
      foreign_index = AdamasV2::ProjectCallableIndex.from_snapshot(foreign_snapshot)
      foreign_catalog = AdamasV2::ProjectCallableCandidateCatalog.from_index(foreign_index)

      catalog.unknown_barriers.map { |entry| {entry.node.source_ref, entry.reason} }.should eq(
        index.inventory.unknowns.map { |entry| {entry.node.source_ref, entry.reason} }
      )
      catalog.unknown_barriers.any? { |entry| entry.reason.unexpanded_hook? }.should be_true
      conditional_barriers = catalog.unknown_barriers.select(&.reason.conditional_declaration_scope?)
      conditional_barriers.size.should eq(1)
      snapshot.resolve(conditional_barriers.first.node).kind.unless?.should be_true
      conditional_barriers.first.lexical_owner.should be_nil

      tree = snapshot.tree_for(catalog.call_sites.first.call.source_ref.unit_key)
      root_if_ref = tree.resolve(tree.root).children.find { |ref| tree.resolve(ref).kind.if? }.not_nil!
      root_if = tree.resolve(root_if_ref)
      then_body = tree.resolve(root_if.children[1])
      then_branch_refs = [then_body.ref] + then_body.children
      root_runtime_if_call = catalog.call_sites.find do |site|
        site.name == "echo" && site.lexical_owner.nil? && site.enclosing_callable.nil? &&
          !site.scope.declaration_scope? && then_branch_refs.includes?(site.call.source_ref.node_ref)
      end.not_nil!
      index.owns_call_site?(root_runtime_if_call).should be_true
      snapshot.resolve(root_runtime_if_call.call).kind.call?.should be_true
      selected = catalog.call_sites.find { |site| site.scope.declaration_scope? }.not_nil!

      foreign_result = foreign_catalog.query(selected)
      foreign_result.should be_a(AdamasV2::ProjectCallableCandidateCatalogRefused)
      foreign_result.as(AdamasV2::ProjectCallableCandidateCatalogRefused).reason.should eq(
        AdamasV2::ProjectCallableCandidateCatalogRefusalReason::ForeignOrStaleSite
      )

      forged = project_callable_catalog_forged_site(selected)
      forged.same?(selected).should be_false
      forged_result = catalog.query(forged)
      forged_result.should be_a(AdamasV2::ProjectCallableCandidateCatalogRefused)
      forged_result.as(AdamasV2::ProjectCallableCandidateCatalogRefused).reason.should eq(
        AdamasV2::ProjectCallableCandidateCatalogRefusalReason::ForeignOrStaleSite
      )

      workspace.write(source + "\n# changed revision\n")
      recaptured = project_callable_catalog_capture(workspace)
      new_snapshot = project_callable_catalog_snapshot(recaptured)
      new_index = AdamasV2::ProjectCallableIndex.from_snapshot(new_snapshot)
      new_site = new_index.inventory.call_sites.first
      stale_result = catalog.query(new_site)
      stale_result.should be_a(AdamasV2::ProjectCallableCandidateCatalogRefused)
      stale_result.as(AdamasV2::ProjectCallableCandidateCatalogRefused).reason.should eq(
        AdamasV2::ProjectCallableCandidateCatalogRefusalReason::ForeignOrStaleSite
      )
    ensure
      workspace.remove
      foreign_workspace.remove
    end
  end

  it "keeps root function and method declarations as source facts and missing names provisional" do
    workspace = ProjectCallableCandidateCatalogSpecWorkspace.new
    begin
      workspace.write(project_callable_catalog_source)
      parsed = project_callable_catalog_capture(workspace)
      snapshot = project_callable_catalog_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      catalog = AdamasV2::ProjectCallableCandidateCatalog.from_index(index)

      typed_root = catalog.templates.find { |candidate| candidate.event.name == "typed_root" }.not_nil!
      typed_root.event.syntax_kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
      typed_root.body.should_not be_nil
      snapshot.resolve(typed_root.body.not_nil!).kind.function_body?.should be_true

      untyped_root = catalog.templates.find { |candidate| candidate.event.name == "untyped_root" }.not_nil!
      untyped_root.event.syntax_kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
      untyped_root.body.should_not be_nil
      snapshot.resolve(untyped_root.body.not_nil!).kind.method_body?.should be_true
      untyped_root.event.signature.should_not be_nil

      typed_root_site = catalog.call_sites.find do |site|
        site.scope.declaration_scope? && site.name == "typed_root"
      end.not_nil!
      typed_root_query = catalog.query(typed_root_site).as(
        AdamasV2::ProjectCallableCandidateCatalogProvisional
      )
      typed_root_query.candidate_templates.size.should eq(1)
      typed_root_query.candidate_templates.first.declaration.same?(typed_root.declaration).should be_true

      untyped_root_site = catalog.call_sites.find do |site|
        site.scope.declaration_scope? && site.name == "untyped_root"
      end.not_nil!
      untyped_root_query = catalog.query(untyped_root_site).as(
        AdamasV2::ProjectCallableCandidateCatalogProvisional
      )
      untyped_root_query.candidate_templates.size.should eq(1)
      untyped_root_query.candidate_templates.first.declaration.same?(untyped_root.declaration).should be_true

      missing_site = catalog.call_sites.find { |site| site.name == "missing_name" }.not_nil!
      missing = catalog.query(missing_site)
      missing.should be_a(AdamasV2::ProjectCallableCandidateCatalogProvisional)
      provisional = missing.as(AdamasV2::ProjectCallableCandidateCatalogProvisional)
      provisional.candidate_templates.should be_empty
      provisional.coverage_state.should eq(index.inventory.coverage_state)
      provisional.unknown_barriers.map { |entry| {entry.node.source_ref, entry.reason} }.should eq(
        index.inventory.unknowns.map { |entry| {entry.node.source_ref, entry.reason} }
      )
    ensure
      workspace.remove
    end
  end

  it "keeps a root callable forall declaration provisional with every inventory barrier" do
    workspace = ProjectCallableCandidateCatalogSpecWorkspace.new
    begin
      workspace.write(<<-CR)
        def identity(value : T) : T forall T
          value
        end

        identity(1_i32)

        class Opaque
          include External
          extend External
        end

        if true
          identity(2_i32)
        end

        unless false
          1
        end
        CR
      parsed = project_callable_catalog_capture(workspace)
      snapshot = project_callable_catalog_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      catalog = AdamasV2::ProjectCallableCandidateCatalog.from_index(index)
      inventory = index.inventory

      generic_method = inventory.events.find do |event|
        event.name == "identity" && event.declaration_kind.method? && event.callable_forall_list
      end.not_nil!
      generic_method.syntax_kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
      generic_method.callable_owner_category.should eq(AdamasV2::ProjectDeclarationCallableOwnerCategory::Root)
      generic_method.lexical_owner.should be_nil
      generic_method.receiver_category.should eq(AdamasV2::ProjectDeclarationReceiverCategory::None)
      snapshot.resolve(generic_method.declaration).kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)

      forall_handle = generic_method.callable_forall_list.not_nil!
      forall_node = snapshot.resolve(forall_handle)
      forall_node.kind.should eq(AdamasV2::SyntaxNodeKind::ForallTypeParameterList)
      forall_names = forall_node.children.map do |ref|
        parameter = snapshot.tree_for(forall_handle.source_ref.unit_key).resolve(ref)
        parameter.kind.should eq(AdamasV2::SyntaxNodeKind::TypeParameter)
        parameter.name.not_nil!
      end
      forall_names.should eq(["T"])
      signature = snapshot.resolve(generic_method.signature.not_nil!)
      signature.children.last.should eq(forall_handle.source_ref.node_ref)

      root_site = inventory.call_sites.find do |site|
        site.scope.declaration_scope? && site.name == "identity"
      end.not_nil!
      root_site.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      root_site.lexical_owner.should be_nil
      root_site.enclosing_callable.should be_nil
      index.owns_call_site?(root_site).should be_true
      snapshot.resolve(root_site.call).kind.call?.should be_true

      tree = snapshot.tree_for(inventory.call_sites.first.call.source_ref.unit_key)
      root_if_ref = tree.resolve(tree.root).children.find { |ref| tree.resolve(ref).kind.if? }.not_nil!
      root_if = tree.resolve(root_if_ref)
      then_body = tree.resolve(root_if.children[1])
      then_branch_refs = [then_body.ref] + then_body.children
      root_runtime_if_site = inventory.call_sites.find do |site|
        site.name == "identity" && site.lexical_owner.nil? && site.enclosing_callable.nil? &&
          !site.scope.declaration_scope? && then_branch_refs.includes?(site.call.source_ref.node_ref)
      end.not_nil!
      index.owns_call_site?(root_runtime_if_site).should be_true
      snapshot.resolve(root_runtime_if_site.call).kind.call?.should be_true

      query = catalog.query(root_site)
      query.should be_a(AdamasV2::ProjectCallableCandidateCatalogProvisional)
      provisional = query.as(AdamasV2::ProjectCallableCandidateCatalogProvisional)
      provisional.call_site.same?(root_site).should be_true
      provisional.coverage_state.should eq(inventory.coverage_state)
      provisional.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      provisional.candidate_templates.size.should eq(1)
      candidate = provisional.candidate_templates.first
      candidate.event.same?(generic_method).should be_true
      candidate.declaration.same?(generic_method.declaration).should be_true
      candidate.signature.should eq(generic_method.signature)
      candidate.body.should_not be_nil
      snapshot.resolve(candidate.body.not_nil!).kind.method_body?.should be_true

      expected_barriers = inventory.unknowns.map { |entry| {entry.node.source_ref, entry.reason} }
      provisional.unknown_barriers.map { |entry| {entry.node.source_ref, entry.reason} }.should eq(expected_barriers)
      root_call_barrier = provisional.unknown_barriers.find do |entry|
        entry.reason.unexpanded_hook? && entry.node.source_ref == root_site.call.source_ref
      end
      root_call_barrier.should_not be_nil
      opaque_include_barrier = provisional.unknown_barriers.find do |entry|
        entry.reason.unexpanded_hook? && snapshot.resolve(entry.node).kind.include?
      end
      opaque_include_barrier.should_not be_nil
      opaque_extend_barrier = provisional.unknown_barriers.find do |entry|
        entry.reason.unexpanded_hook? && snapshot.resolve(entry.node).kind.to_s == "Extend"
      end
      opaque_extend_barrier.should_not be_nil
      conditional_barriers = provisional.unknown_barriers.select(&.reason.conditional_declaration_scope?)
      conditional_barriers.size.should eq(1)
      snapshot.resolve(conditional_barriers.first.node).kind.unless?.should be_true
      conditional_barriers.first.lexical_owner.should be_nil
    ensure
      workspace.remove
    end
  end

  it "returns defensive copies without converting provisional discovery into absence or readiness" do
    workspace = ProjectCallableCandidateCatalogSpecWorkspace.new
    begin
      workspace.write(project_callable_catalog_source)
      parsed = project_callable_catalog_capture(workspace)
      snapshot = project_callable_catalog_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      catalog = AdamasV2::ProjectCallableCandidateCatalog.from_index(index)
      site = catalog.call_sites.find { |candidate| candidate.scope.declaration_scope? }.not_nil!
      result = catalog.query(site).as(AdamasV2::ProjectCallableCandidateCatalogProvisional)
      initial_template_count = catalog.templates.size
      initial_site_count = catalog.call_sites.size
      initial_barrier_count = catalog.unknown_barriers.size
      initial_candidate_count = result.candidate_templates.size
      initial_view_barrier_count = result.unknown_barriers.size

      catalog.templates.clear
      catalog.call_sites.clear
      catalog.unknown_barriers.clear
      result.candidate_templates.clear
      result.unknown_barriers.clear

      catalog.templates.size.should eq(initial_template_count)
      catalog.call_sites.size.should eq(initial_site_count)
      catalog.unknown_barriers.size.should eq(initial_barrier_count)
      repeated = catalog.query(site).as(AdamasV2::ProjectCallableCandidateCatalogProvisional)
      repeated.candidate_templates.size.should eq(initial_candidate_count)
      repeated.unknown_barriers.size.should eq(initial_view_barrier_count)
    ensure
      workspace.remove
    end
  end
end
