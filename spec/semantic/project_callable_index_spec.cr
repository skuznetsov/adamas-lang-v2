require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"

private class ProjectCallableIndexSpecWorkspace
  getter root : String
  @owned : Bool = false
  @created_files : Array(String) = [] of String

  def initialize
    @root = ""
    parent = File.realpath(Dir.tempdir)
    32.times do
      candidate = File.join(parent, "adamas-v2-project-callable-index-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = File.realpath(candidate)
        @owned = true
        break
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive callable index fixture directory") unless @owned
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
      raise IO::Error.new("owned callable index fixture directory changed identity")
    end
    @created_files.each do |name|
      path = File.join(@root, name)
      if File.symlink?(path) || File.file?(path)
        File.delete(path)
      elsif File.exists?(path)
        raise IO::Error.new("unexpected entry in owned callable index fixture directory")
      end
    end
    Dir.delete(@root)
    @owned = false
  end
end

private def project_callable_capture(workspace : ProjectCallableIndexSpecWorkspace) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-callable-index-spec",
    resolution_root_id: "project-callable-index-spec-root"
  )
  session_budget = AdamasV2::CompileSessionBudget.new(
    max_units: 4,
    max_require_edges: 4_i64,
    max_dependency_depth: 2,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 32_768_i64,
    parse_budget: AdamasV2::ParseBudget.new(max_nesting: 32, max_nodes: 4_000, max_ast_depth: 128)
  )
  parsed = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: session_budget
  ).run(root_path: workspace.path("root.cr"))
  parsed
end

private def project_callable_assert_ready(parsed : AdamasV2::ParsedSourceSnapshot) : Nil
  parsed.parses.values.each do |result|
    result.status.should eq(AdamasV2::ParseStatus::Complete)
  end
  parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
  parsed.diagnostic_count.should eq(0)
end

private def project_callable_budget(max_events : Int64 = 4_000_i64) : AdamasV2::ProjectNominalIndexBudget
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

private def project_callable_snapshot(parsed : AdamasV2::ParsedSourceSnapshot) : AdamasV2::ProjectHirSourceSnapshot
  captured = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, project_callable_budget)
  captured.should be_a(AdamasV2::ProjectHirSourceSnapshot)
  captured.as(AdamasV2::ProjectHirSourceSnapshot)
end

private def project_callable_root_call(
  parsed : AdamasV2::ParsedSourceSnapshot,
  snapshot : AdamasV2::ProjectHirSourceSnapshot,
  name : String = "pick",
) : AdamasV2::ProjectHirNodeHandle
  tree = snapshot.tree_for(parsed.sources.root)
  node = tree.nodes.find do |candidate|
    candidate.kind.call? && candidate.call_form == AdamasV2::CallForm::ReceiverParenthesized && candidate.name == name
  end
  node.should_not be_nil
  snapshot.handle(parsed.sources.root, tree, node.not_nil!.ref)
end

private def project_callable_parameter_type(
  snapshot : AdamasV2::ProjectHirSourceSnapshot,
  signature_handle : AdamasV2::ProjectHirNodeHandle,
) : Tuple(String, Bool)
  tree = snapshot.tree_for(signature_handle.source_ref.unit_key)
  signature = snapshot.resolve(signature_handle)
  signature.kind.method_signature?.should be_true
  parameter_ref = signature.children.first
  parameter = tree.resolve(parameter_ref)
  parameter.kind.method_parameter?.should be_true
  type_node = tree.resolve(parameter.children.first)
  type_node.kind.path?.should be_true
  segment = tree.resolve(type_node.children.first)
  {segment.name.not_nil!, type_node.path_is_absolute}
end

private def project_callable_type_fixture(value : String, extra_method : String = "") : String
  <<-CR
    class Ops
      def self.pick(value : ::Int32) : ::Int32
        value
      end
      #{extra_method}
    end
    Ops.pick(#{value})
    CR
end

describe "ProjectCallableIndex exact typed selection" do
  it "refuses block-argument calls before positional arity classification" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    control_workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        class Ops
          def self.pick(value : ::Int32) : ::Int32
            value
          end
        end
        Ops.pick(41, &handler)
        CR
      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      tree = snapshot.tree_for(parsed.sources.root)
      calls = tree.nodes.select do |node|
        node.kind.call? && node.call_form == AdamasV2::CallForm::ReceiverParenthesized && node.name == "pick"
      end.sort_by(&.span.start_byte)
      calls.size.should eq(1)

      captured = calls.first
      captured.children.size.should eq(3)
      tree.resolve(captured.children.last).kind.block_argument?.should be_true
      captured_handle = snapshot.handle(parsed.sources.root, tree, captured.ref)
      unknown = index.lookup(captured_handle, [
        AdamasV2::ProjectCallableScalarType::Int32,
        AdamasV2::ProjectCallableScalarType::Bool,
      ])
      unknown.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      unknown.as(AdamasV2::ProjectCallableLookupUnknown).reason.should eq(
        AdamasV2::ProjectCallableUnknownReason::UnsupportedCallShape
      )

      # Keep the positive control in its own inventory: an unrelated unresolved
      # block-argument call is itself a declaration barrier for this profile.
      control_workspace.write("root.cr", <<-CR)
        class Ops
          def self.pick(value : ::Int32) : ::Int32
            value
          end
        end
        Ops.pick(41)
        CR
      control_parsed = project_callable_capture(control_workspace)
      project_callable_assert_ready(control_parsed)
      control_snapshot = project_callable_snapshot(control_parsed)
      control_index = AdamasV2::ProjectCallableIndex.from_snapshot(control_snapshot)
      control_tree = control_snapshot.tree_for(control_parsed.sources.root)
      positional = control_tree.nodes.find do |node|
        node.kind.call? && node.call_form == AdamasV2::CallForm::ReceiverParenthesized && node.name == "pick"
      end.not_nil!
      positional.children.size.should eq(2)
      positional_handle = control_snapshot.handle(control_parsed.sources.root, control_tree, positional.ref)
      found = control_index.lookup(positional_handle, [AdamasV2::ProjectCallableScalarType::Int32])
      found.should be_a(AdamasV2::ProjectCallableLookupFound)
      found.as(AdamasV2::ProjectCallableLookupFound).argument_types.should eq([
        AdamasV2::ProjectCallableScalarType::Int32,
      ])
    ensure
      workspace.remove
      control_workspace.remove
    end
  end

  it "selects full scalar signatures from the same snapshot without inferring argument types" do
    int_workspace = ProjectCallableIndexSpecWorkspace.new
    bool_workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      int_workspace.write("root.cr", project_callable_type_fixture("41", <<-CR))
        def self.pick(value : ::Bool) : ::Bool
          value
        end
        CR
      bool_workspace.write("root.cr", project_callable_type_fixture("true", <<-CR))
        def self.pick(value : ::Bool) : ::Bool
          value
        end
        CR

      int_parsed = project_callable_capture(int_workspace)
      bool_parsed = project_callable_capture(bool_workspace)
      project_callable_assert_ready(int_parsed)
      project_callable_assert_ready(bool_parsed)
      int_snapshot = project_callable_snapshot(int_parsed)
      bool_snapshot = project_callable_snapshot(bool_parsed)
      int_index = AdamasV2::ProjectCallableIndex.from_snapshot(int_snapshot)
      bool_index = AdamasV2::ProjectCallableIndex.from_snapshot(bool_snapshot)

      int_result = int_index.lookup(project_callable_root_call(int_parsed, int_snapshot), [AdamasV2::ProjectCallableScalarType::Int32])
      int_result.should be_a(AdamasV2::ProjectCallableLookupFound)
      int_found = int_result.as(AdamasV2::ProjectCallableLookupFound)
      int_found.argument_types.should eq([AdamasV2::ProjectCallableScalarType::Int32])
      int_found.result_type.should eq(AdamasV2::ProjectCallableScalarType::Int32)
      project_callable_parameter_type(int_snapshot, int_found.signature).should eq({"Int32", true})
      int_candidates = int_index.inventory.events.select { |event| event.name == "pick" }
      selected_int = int_candidates.find do |event|
        signature = int_snapshot.resolve(event.signature.not_nil!)
        parameter = int_snapshot.tree_for(event.signature.not_nil!.source_ref.unit_key).resolve(signature.children.first)
        type_node = int_snapshot.tree_for(event.signature.not_nil!.source_ref.unit_key).resolve(parameter.children.first)
        segment = int_snapshot.tree_for(event.signature.not_nil!.source_ref.unit_key).resolve(type_node.children.first)
        segment.name == "Int32"
      end.not_nil!
      int_found.declaration.source_ref.should eq(selected_int.declaration.source_ref)
      int_found.project_source_capture_event_ordinal.should eq(selected_int.project_source_capture_event_ordinal)
      mutable_int_types = int_found.argument_types
      mutable_int_types.clear
      int_found.argument_types.should eq([AdamasV2::ProjectCallableScalarType::Int32])

      bool_result = bool_index.lookup(project_callable_root_call(bool_parsed, bool_snapshot), [AdamasV2::ProjectCallableScalarType::Bool])
      bool_result.should be_a(AdamasV2::ProjectCallableLookupFound)
      bool_found = bool_result.as(AdamasV2::ProjectCallableLookupFound)
      bool_found.result_type.should eq(AdamasV2::ProjectCallableScalarType::Bool)
      project_callable_parameter_type(bool_snapshot, bool_found.signature).should eq({"Bool", true})
    ensure
      int_workspace.remove
      bool_workspace.remove
    end
  end

  it "keeps root forall candidates unknown while the nongeneric control remains selectable" do
    generic_workspace = ProjectCallableIndexSpecWorkspace.new
    fixed_workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      generic_workspace.write("root.cr", <<-CR)
        def identity(value : T) : T forall T
          value
        end
        identity(41)
        CR
      fixed_workspace.write("root.cr", <<-CR)
        def identity(value : ::Int32) : ::Int32
          value
        end
        identity(41)
        CR

      generic_parsed = project_callable_capture(generic_workspace)
      fixed_parsed = project_callable_capture(fixed_workspace)
      project_callable_assert_ready(generic_parsed)
      project_callable_assert_ready(fixed_parsed)
      generic_snapshot = project_callable_snapshot(generic_parsed)
      fixed_snapshot = project_callable_snapshot(fixed_parsed)
      generic_index = AdamasV2::ProjectCallableIndex.from_snapshot(generic_snapshot)
      fixed_index = AdamasV2::ProjectCallableIndex.from_snapshot(fixed_snapshot)
      generic_site = generic_index.inventory.call_sites.find { |site| site.name == "identity" }.not_nil!
      fixed_site = fixed_index.inventory.call_sites.find { |site| site.name == "identity" }.not_nil!

      generic_site.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      generic = generic_index.lookup_for_batch(
        generic_site,
        [AdamasV2::ProjectCallableScalarType::Int32]
      )
      generic.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      generic.as(AdamasV2::ProjectCallableLookupUnknown).reason.should eq(
        AdamasV2::ProjectCallableUnknownReason::UnsupportedCandidate
      )

      fixed_site.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      fixed = fixed_index.lookup_for_batch(
        fixed_site,
        [AdamasV2::ProjectCallableScalarType::Int32]
      )
      fixed.should be_a(AdamasV2::ProjectCallableLookupFound)
      fixed.as(AdamasV2::ProjectCallableLookupFound).result_type.should eq(
        AdamasV2::ProjectCallableScalarType::Int32
      )
    ensure
      generic_workspace.remove
      fixed_workspace.remove
    end
  end

  it "returns a bounded known no-match, not an Unknown, for a fully known type mismatch" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("root.cr", project_callable_type_fixture("true"))
      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)

      result = index.lookup(project_callable_root_call(parsed, snapshot), [AdamasV2::ProjectCallableScalarType::Bool])
      result.should be_a(AdamasV2::ProjectCallableLookupAbsent)
      absent = result.as(AdamasV2::ProjectCallableLookupAbsent)
      absent.method_name.should eq("pick")
      absent.known_candidate_count.should eq(1)
    ensure
      workspace.remove
    end
  end

  it "uses the later exact signature in a source-ordered reopening" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        class Ops
          def self.pick(value : ::Int32) : ::Int32
            1
          end
        end
        class Ops
          def self.pick(value : ::Int32) : ::Int32
            2
          end
        end
        Ops.pick(41)
        CR
      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      result = index.lookup(project_callable_root_call(parsed, snapshot), [AdamasV2::ProjectCallableScalarType::Int32])
      result.should be_a(AdamasV2::ProjectCallableLookupFound)
      found = result.as(AdamasV2::ProjectCallableLookupFound)
      candidates = index.inventory.events.select { |event| event.name == "pick" }
      candidates.size.should eq(2)
      later = candidates.max_by(&.project_source_capture_event_ordinal)
      found.declaration.source_ref.should eq(later.declaration.source_ref)
      found.project_source_capture_event_ordinal.should eq(later.project_source_capture_event_ordinal)
    ensure
      workspace.remove
    end
  end

  it "keeps a same-name unsupported candidate from silently selecting a supported overload" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("root.cr", project_callable_type_fixture("41", <<-CR))
        def self.pick(value : Array(::Int32)) : ::Int32
          0
        end
        CR
      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)

      result = index.lookup(project_callable_root_call(parsed, snapshot), [AdamasV2::ProjectCallableScalarType::Int32])
      result.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      result.as(AdamasV2::ProjectCallableLookupUnknown).reason.should eq(AdamasV2::ProjectCallableUnknownReason::UnsupportedTypeIdentity)
    ensure
      workspace.remove
    end
  end

  it "does not fall back by name or arity when a call is outside the indexed candidates" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        class Ops
          def self.pick(value : ::Int32) : ::Int32
            value
          end
        end
        Ops.missing(41)
        CR
      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      call = project_callable_root_call(parsed, snapshot, "missing")

      missing_name = index.lookup(call, [AdamasV2::ProjectCallableScalarType::Int32])
      missing_name.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      missing_name.as(AdamasV2::ProjectCallableLookupUnknown).reason.should eq(
        AdamasV2::ProjectCallableUnknownReason::MissingMethodNameWitness
      )
      wrong_arity = index.lookup(call, [] of AdamasV2::ProjectCallableScalarType)
      wrong_arity.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      wrong_arity.as(AdamasV2::ProjectCallableLookupUnknown).reason.should eq(
        AdamasV2::ProjectCallableUnknownReason::UnsupportedCallShape
      )
    ensure
      workspace.remove
    end
  end

  it "leaves generic owners and uncertain type identities unresolved" do
    generic_workspace = ProjectCallableIndexSpecWorkspace.new
    shadow_workspace = ProjectCallableIndexSpecWorkspace.new
    unqualified_workspace = ProjectCallableIndexSpecWorkspace.new
    qualified_header_workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      generic_workspace.write("root.cr", <<-CR)
        class Ops(T)
          def self.pick(value : ::Int32) : ::Int32
            value
          end
        end
        Ops.pick(41)
        CR
      shadow_workspace.write("root.cr", <<-CR)
        class Int32
        end
        class Ops
          def self.pick(value : ::Int32) : ::Int32
            value
          end
        end
        Ops.pick(41)
        CR
      unqualified_workspace.write("root.cr", <<-CR)
        class Ops
          def self.pick(value : Int32) : ::Int32
            value
          end
        end
        Ops.pick(41)
        CR
      qualified_header_workspace.write("root.cr", <<-CR)
        module Demo
        end
        class Demo::Ops
          def self.pick(value : ::Int32) : ::Int32
            value
          end
        end
        def caller(value : ::Int32) : ::Int32
          Demo::Ops.pick(value)
        end
        caller(41)
        CR

      {
        {generic_workspace, AdamasV2::ProjectCallableUnknownReason::UnsupportedOwnerProfile},
        {shadow_workspace, AdamasV2::ProjectCallableUnknownReason::UnsupportedTypeIdentity},
        {unqualified_workspace, AdamasV2::ProjectCallableUnknownReason::UnsupportedTypeIdentity},
      }.each do |workspace, expected_reason|
        parsed = project_callable_capture(workspace)
        project_callable_assert_ready(parsed)
        snapshot = project_callable_snapshot(parsed)
        index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
        result = index.lookup(project_callable_root_call(parsed, snapshot), [AdamasV2::ProjectCallableScalarType::Int32])
        result.should be_a(AdamasV2::ProjectCallableLookupUnknown)
        result.as(AdamasV2::ProjectCallableLookupUnknown).reason.should eq(expected_reason)
      end

      parsed = project_callable_capture(qualified_header_workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      site = index.inventory.call_sites.find do |candidate|
        candidate.name == "pick"
      end.not_nil!
      site.scope.should eq(AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan)
      result = AdamasV2::ProjectCallableBatchSession.new(index).select(
        site,
        [AdamasV2::ProjectCallableScalarType::Int32]
      )
      result.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      result.as(AdamasV2::ProjectCallableLookupUnknown).reason.should eq(
        AdamasV2::ProjectCallableUnknownReason::UnsupportedOwnerProfile
      )
    ensure
      generic_workspace.remove
      shadow_workspace.remove
      unqualified_workspace.remove
      qualified_header_workspace.remove
    end
  end

  it "selects the declaration signature without checking its method body type" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        class Ops
          def self.pick(value : ::Int32) : ::Int32
            true
          end
        end
        Ops.pick(41)
        CR
      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      call = project_callable_root_call(parsed, snapshot)

      index.inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      target_unknowns = index.inventory.unknowns
      target_unknowns.size.should eq(1)
      target_unknowns.first.node.source_ref.should eq(call.source_ref)
      target_unknowns.first.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook)

      result = index.lookup(call, [AdamasV2::ProjectCallableScalarType::Int32])
      result.should be_a(AdamasV2::ProjectCallableLookupFound)
      result.as(AdamasV2::ProjectCallableLookupFound).result_type.should eq(
        AdamasV2::ProjectCallableScalarType::Int32
      )
    ensure
      workspace.remove
    end
  end

  it "selects root functions from a direct nominal method body by exact call-site ownership" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        def increment(value : ::Int32) : ::Int32
          value + 1
        end
        class Inner
          def self.run(value : ::Int32) : ::Int32
            increment(increment(value))
          end
        end
        increment(41)
        Inner.run(41)
        CR

      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      session = AdamasV2::ProjectCallableBatchSession.new(index)
      sites = index.inventory.call_sites

      increment_event = index.inventory.events.find { |event| event.name == "increment" }.not_nil!
      increment_event.syntax_kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
      inner_event = index.inventory.events.find do |event|
        event.name == "Inner" && event.declaration_kind.class?
      end.not_nil!
      run_event = index.inventory.events.find do |event|
        event.name == "run" && event.declaration_kind.method?
      end.not_nil!

      method_calls = sites.select do |site|
        site.name == "increment" && site.scope == AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan
      end
      method_calls.size.should eq(2)
      method_calls.each do |site|
        site.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
        site.lexical_owner.not_nil!.source_ref.should eq(inner_event.declaration.source_ref)
        site.enclosing_callable.not_nil!.source_ref.should eq(run_event.declaration.source_ref)
        site.enclosing_callable_category.should eq(AdamasV2::ProjectDeclarationCallableOwnerCategory::Nominal)
        selected = session.select(site, [AdamasV2::ProjectCallableScalarType::Int32])
        selected.should be_a(AdamasV2::ProjectCallableLookupFound)
        selected.as(AdamasV2::ProjectCallableLookupFound).declaration.source_ref.should eq(
          increment_event.declaration.source_ref
        )
        selection = session.selection_for(site).not_nil!
        selection.call_site.same?(site).should be_true
        selection.result.should be_a(AdamasV2::ProjectCallableLookupFound)
      end

      declaration_calls = sites.select(&.scope.declaration_scope?)
      declaration_calls.size.should eq(2)
      declaration_calls.each do |site|
        site.lexical_owner.should be_nil
        site.enclosing_callable.should be_nil
        site.enclosing_callable_category.should eq(AdamasV2::ProjectDeclarationCallableOwnerCategory::NotCallable)
        site.lexical_owner_namespace.id.should eq(snapshot.nominal_index.root_namespace_ref.id)
        argument_types = [AdamasV2::ProjectCallableScalarType::Int32]
        selected = session.select(site, argument_types)
        selected.should be_a(AdamasV2::ProjectCallableLookupFound)
        argument_types.clear
        session.selection_for(site).not_nil!.argument_types.should eq(
          [AdamasV2::ProjectCallableScalarType::Int32]
        )
      end

      reconciliation = session.finish
      reconciliation.should be_a(AdamasV2::ProjectCallableBatchReconciled)
      reconciliation.as(AdamasV2::ProjectCallableBatchReconciled).raw_coverage_state.should eq(
        AdamasV2::ProjectDeclarationCoverageState::Partial
      )
    ensure
      workspace.remove
    end
  end

  it "does not select a root function through a same-name direct owner method" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        def pick(value : ::Int32) : ::Int32
          value
        end
        class Inner
          def self.pick(value : ::Int32) : ::Int32
            value
          end
          def self.run(value : ::Int32) : ::Int32
            pick(value)
          end
        end
        Inner.run(41)
        CR
      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      site = index.inventory.call_sites.find do |candidate|
        candidate.name == "pick" && candidate.scope == AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan
      end.not_nil!

      result = AdamasV2::ProjectCallableBatchSession.new(index).select(
        site,
        [AdamasV2::ProjectCallableScalarType::Int32]
      )
      result.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      result.as(AdamasV2::ProjectCallableLookupUnknown).reason.should eq(
        AdamasV2::ProjectCallableUnknownReason::UnsupportedOwnerProfile
      )
    ensure
      workspace.remove
    end
  end

  it "keeps an unrelated hook after the target call as an independent barrier" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        class Ops
          def self.pick(value : ::Int32) : ::Int32
            value
          end
        end
        Ops.pick(41)
        after_hook()
        CR
      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      call = project_callable_root_call(parsed, snapshot)

      result = index.lookup(call, [AdamasV2::ProjectCallableScalarType::Int32])
      result.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      unknown = result.as(AdamasV2::ProjectCallableLookupUnknown)
      unknown.reason.should eq(AdamasV2::ProjectCallableUnknownReason::OtherDeclarationBarrier)
      after = unknown.barriers.map { |handle| snapshot.resolve(handle) }.find { |node| node.name == "after_hook" }
      after.should_not be_nil
      unknown.barriers.size.should eq(2)
    ensure
      workspace.remove
    end
  end

  it "keeps a required-child hook as an independent barrier" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("child.cr", "child_hook()\n")
      workspace.write("root.cr", <<-CR)
        require "./child"
        class Ops
          def self.pick(value : ::Int32) : ::Int32
            value
          end
        end
        Ops.pick(41)
        CR
      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      call = project_callable_root_call(parsed, snapshot)

      result = index.lookup(call, [AdamasV2::ProjectCallableScalarType::Int32])
      result.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      unknown = result.as(AdamasV2::ProjectCallableLookupUnknown)
      unknown.reason.should eq(AdamasV2::ProjectCallableUnknownReason::OtherDeclarationBarrier)
      child_key = parsed.sources.units.values.find { |unit| unit.canonical_absolute_path == workspace.path("child.cr") }.not_nil!.key
      unknown.barriers.any? { |handle| handle.source_ref.unit_key == child_key }.should be_true
      unknown.barriers.size.should eq(2)
    ensure
      workspace.remove
    end
  end

  it "blocks every other hook in replay order, including hooks in a required unit" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("child.cr", "child_hook()\n")
      workspace.write("root.cr", <<-CR)
        before_hook()
        require "./child"
        class Ops
          def self.pick(value : ::Int32) : ::Int32
            value
          end
        end
        Ops.pick(41)
        after_hook()
        CR
      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      call = project_callable_root_call(parsed, snapshot)
      result = index.lookup(call, [AdamasV2::ProjectCallableScalarType::Int32])
      result.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      unknown = result.as(AdamasV2::ProjectCallableLookupUnknown)
      unknown.reason.should eq(AdamasV2::ProjectCallableUnknownReason::OtherDeclarationBarrier)
      unknown.barriers.size.should eq(4)

      child_key = parsed.sources.units.values.find { |unit| unit.canonical_absolute_path == workspace.path("child.cr") }.not_nil!.key
      barrier_nodes = unknown.barriers.map { |handle| {handle, snapshot.resolve(handle)} }
      barrier_nodes.size.should eq(4)
      before = barrier_nodes.find { |entry| entry[1].name == "before_hook" }.not_nil!
      child = barrier_nodes.find { |entry| entry[0].source_ref.unit_key == child_key }.not_nil!
      target = barrier_nodes.find { |entry| entry[0].source_ref == call.source_ref }.not_nil!
      after = barrier_nodes.find { |entry| entry[1].name == "after_hook" }.not_nil!
      before[0].source_ref.unit_key.should eq(parsed.sources.root)
      after[0].source_ref.unit_key.should eq(parsed.sources.root)
      before[0].source_ref.node_ref.should_not eq(call.source_ref.node_ref)
      before[0].source_ref.node_ref.should_not eq(after[0].source_ref.node_ref)
      before[0].source_ref.node_ref.validate_for!(snapshot.tree_for(parsed.sources.root).arena_id, snapshot.tree_for(parsed.sources.root).node_count)
      before_ordinal = index.inventory.unknowns.find { |entry| entry.node.source_ref == before[0].source_ref }.not_nil!.project_source_capture_event_ordinal
      child_ordinal = index.inventory.unknowns.find { |entry| entry.node.source_ref == child[0].source_ref }.not_nil!.project_source_capture_event_ordinal
      target_ordinal = index.inventory.unknowns.find { |entry| entry.node.source_ref == target[0].source_ref }.not_nil!.project_source_capture_event_ordinal
      after_ordinal = index.inventory.unknowns.find { |entry| entry.node.source_ref == after[0].source_ref }.not_nil!.project_source_capture_event_ordinal
      before_ordinal.should be < child_ordinal
      child_ordinal.should be < target_ordinal
      target_ordinal.should be < after_ordinal

      mutable_barriers = unknown.barriers
      mutable_barriers.clear
      unknown.barriers.size.should eq(4)
      index.inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      index.inventory.unknowns.map(&.project_source_capture_event_ordinal).should eq(
        index.inventory.unknowns.map(&.project_source_capture_event_ordinal).sort
      )
    ensure
      workspace.remove
    end
  end

  it "does not spend the legacy nominal event budget on method inventory facts" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        before_hook()
        class Ops
          def self.pick(value : ::Int32) : ::Int32
            value
          end
          def self.other(value : ::Bool) : ::Bool
            value
          end
        end
        Ops.pick(41)
        CR
      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      built = AdamasV2::ProjectNominalIndexBuilder.build(parsed, project_callable_budget(1_i64))
      built.should be_a(AdamasV2::ProjectNominalIndexed)
      nominal = built.as(AdamasV2::ProjectNominalIndexed).snapshot
      nominal.event_count.should eq(1)
      nominal.source_declaration_events.size.should eq(3)
      nominal.events.map(&.source_event_ordinal).should eq([0])
      nominal.events.map(&.project_event_ordinal).should eq([0_i64])
      nominal.source_declaration_events.map(&.source_capture_event_ordinal).should eq([1, 2, 3])
      nominal.source_declaration_events.map(&.full_source_event_ordinal).should eq([0, 1, 2])
      nominal.source_declaration_events.last.not_nil!.project_source_capture_event_ordinal.should be >
                                                                                                  nominal.source_declaration_events.last.not_nil!.project_full_source_event_ordinal
    ensure
      workspace.remove
    end
  end

  it "rejects foreign and recaptured call handles" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    foreign_workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      source = project_callable_type_fixture("41")
      workspace.write("root.cr", source)
      foreign_workspace.write("root.cr", source)

      first_parsed = project_callable_capture(workspace)
      project_callable_assert_ready(first_parsed)
      first_snapshot = project_callable_snapshot(first_parsed)
      first_index = AdamasV2::ProjectCallableIndex.from_snapshot(first_snapshot)
      old_handle = project_callable_root_call(first_parsed, first_snapshot)

      recaptured_parsed = project_callable_capture(workspace)
      project_callable_assert_ready(recaptured_parsed)
      recaptured_snapshot = project_callable_snapshot(recaptured_parsed)
      recaptured_index = AdamasV2::ProjectCallableIndex.from_snapshot(recaptured_snapshot)
      fresh_handle = project_callable_root_call(recaptured_parsed, recaptured_snapshot)
      recaptured_index.lookup(old_handle, [AdamasV2::ProjectCallableScalarType::Int32]).should be_a(
        AdamasV2::ProjectCallableLookupInvalidReference
      )
      recaptured_index.lookup(fresh_handle, [AdamasV2::ProjectCallableScalarType::Int32]).should be_a(
        AdamasV2::ProjectCallableLookupFound
      )

      foreign_parsed = project_callable_capture(foreign_workspace)
      project_callable_assert_ready(foreign_parsed)
      foreign_snapshot = project_callable_snapshot(foreign_parsed)
      foreign_index = AdamasV2::ProjectCallableIndex.from_snapshot(foreign_snapshot)
      foreign_index.lookup(old_handle, [AdamasV2::ProjectCallableScalarType::Int32]).should be_a(
        AdamasV2::ProjectCallableLookupInvalidReference
      )
    ensure
      workspace.remove
      foreign_workspace.remove
    end
  end

  it "retains an UnexpandedMacro barrier after macro syntax parses successfully" do
    workspace = ProjectCallableIndexSpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        macro pick(x)
          {{x}}
        end
        pick(41)
        CR
      parsed = project_callable_capture(workspace)
      project_callable_assert_ready(parsed)
      snapshot = project_callable_snapshot(parsed)
      tree = snapshot.tree_for(parsed.sources.root)
      macro_node = tree.nodes.find(&.kind.macro_def?).not_nil!
      inventory = AdamasV2::ProjectDeclarationInventory.from_snapshot(snapshot)

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      inventory.unknowns.any? do |unknown|
        unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::UnexpandedMacro &&
          unknown.node.source_ref.node_ref == macro_node.ref
      end.should be_true
    ensure
      workspace.remove
    end
  end
end
