# Project source-ordered declaration inventory contract.
require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"

private class ProjectDeclarationInventorySpecWorkspace
  getter root : String
  @owned : Bool = false
  @created_files : Array(String) = [] of String

  def initialize
    @root = ""
    parent = File.realpath(Dir.tempdir)
    32.times do
      candidate = File.join(parent, "adamas-v2-project-declaration-inventory-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = candidate
        @owned = true
        begin
          @root = File.realpath(candidate)
        rescue ex
          Dir.delete(candidate)
          @owned = false
          raise ex
        end
        break
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive declaration inventory fixture directory") unless @owned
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
      raise IO::Error.new("owned declaration inventory fixture directory changed identity")
    end
    @created_files.each do |name|
      path = File.join(@root, name)
      if File.symlink?(path) || File.file?(path)
        File.delete(path)
      elsif File.exists?(path)
        raise IO::Error.new("unexpected entry in owned declaration inventory fixture directory")
      end
    end
    Dir.delete(@root)
    @owned = false
  end
end

private def project_declaration_inventory_capture(workspace : ProjectDeclarationInventorySpecWorkspace)
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-declaration-inventory-spec",
    resolution_root_id: "project-declaration-inventory-spec-root"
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
  parsed.parses.values.each do |result|
    result.status.should eq(AdamasV2::ParseStatus::Complete)
  end
  parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
  parsed.diagnostic_count.should eq(0)
  parsed
end

private def project_declaration_inventory_budget(max_events : Int64 = 4_000_i64) : AdamasV2::ProjectNominalIndexBudget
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

private def project_declaration_inventory_snapshot(parsed : AdamasV2::ParsedSourceSnapshot) : AdamasV2::ProjectHirSourceSnapshot
  captured = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, project_declaration_inventory_budget)
  captured.should be_a(AdamasV2::ProjectHirSourceSnapshot)
  captured.as(AdamasV2::ProjectHirSourceSnapshot)
end

private def project_declaration_inventory_for(snapshot : AdamasV2::ProjectHirSourceSnapshot) : AdamasV2::ProjectDeclarationInventory
  AdamasV2::ProjectDeclarationInventory.from_snapshot(snapshot)
end

describe "ProjectDeclarationInventory source facts" do
  it "retains root FunctionDef and MethodDef provenance under one root callable category" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        def typed_root(value : Int32) : Int32
          value
        end
        def untyped_root
        end
        CR
      parsed = project_declaration_inventory_capture(workspace)
      snapshot = project_declaration_inventory_snapshot(parsed)
      inventory = project_declaration_inventory_for(snapshot)

      typed = inventory.events.find { |event| event.name == "typed_root" }.not_nil!
      untyped = inventory.events.find { |event| event.name == "untyped_root" }.not_nil!
      typed.syntax_kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
      untyped.syntax_kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Complete)
      inventory.unknowns.size.should eq(0)
      inventory.events.size.should eq(2)
      [typed, untyped].each do |event|
        event.callable_owner_category.should eq(AdamasV2::ProjectDeclarationCallableOwnerCategory::Root)
        event.receiver_category.should eq(AdamasV2::ProjectDeclarationReceiverCategory::None)
        event.lexical_owner.should be_nil
        event.lexical_owner_namespace.should eq(snapshot.nominal_index.root_namespace_ref)
      end
      snapshot.resolve(typed.signature.not_nil!).kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
      snapshot.resolve(untyped.signature.not_nil!).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
      snapshot.resolve(typed.declaration).kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
      snapshot.resolve(untyped.declaration).kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)

      exposed_name = typed.name
      exposed_name.to_unsafe[0] = 0x58_u8
      typed.name.should eq("typed_root")
      snapshot.resolve(typed.declaration).name.should eq("typed_root")
    ensure
      workspace.remove
    end
  end

  it "projects root and nominal callable forall handles without confusing owner generics" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        def identity(value : T) : T forall T
          value
        end
        identity(1_i32)

        class ForallContainer(T)
          def echo(value : U) : U forall U
            value
          end
        end
        CR
      parsed = project_declaration_inventory_capture(workspace)
      snapshot = project_declaration_inventory_snapshot(parsed)
      inventory = project_declaration_inventory_for(snapshot)

      root_method = inventory.events.find do |event|
        event.name == "identity" && event.declaration_kind.method?
      end.not_nil!
      root_method.syntax_kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
      root_method.callable_owner_category.should eq(AdamasV2::ProjectDeclarationCallableOwnerCategory::Root)
      root_method.lexical_owner.should be_nil
      root_method.generic_parameter_list.should be_nil
      root_forall = root_method.callable_forall_list.not_nil!
      root_forall_node = snapshot.resolve(root_forall)
      root_forall_node.kind.should eq(AdamasV2::SyntaxNodeKind::ForallTypeParameterList)
      root_forall_node.children.map { |ref| snapshot.tree_for(root_forall.source_ref.unit_key).resolve(ref).name.not_nil! }.should eq(["T"])
      root_signature = snapshot.resolve(root_method.signature.not_nil!)
      root_signature.children.last.should eq(root_forall.source_ref.node_ref)
      snapshot.resolve(root_method.declaration).kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)

      root_call = inventory.call_sites.find { |site| site.name == "identity" }.not_nil!
      root_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      root_call.lexical_owner.should be_nil
      root_call.enclosing_callable.should be_nil
      root_call.source_capture_event_ordinal.should be > root_method.source_capture_event_ordinal
      root_call.project_source_capture_event_ordinal.should be > root_method.project_source_capture_event_ordinal
      root_call_node = snapshot.resolve(root_call.call)
      root_call_node.kind.call?.should be_true
      root_call_node.name.should eq("identity")
      root_call.call.source_ref.unit_key.should eq(root_method.declaration.source_ref.unit_key)

      nominal_owner = inventory.events.find do |event|
        event.name == "ForallContainer" && event.declaration_kind.class?
      end.not_nil!
      nominal_method = inventory.events.find do |event|
        event.name == "echo" && event.declaration_kind.method?
      end.not_nil!
      nominal_owner.generic_parameter_list.should_not be_nil
      snapshot.resolve(nominal_owner.generic_parameter_list.not_nil!).kind.should eq(AdamasV2::SyntaxNodeKind::TypeParameterList)
      nominal_method.lexical_owner.not_nil!.source_ref.should eq(nominal_owner.declaration.source_ref)
      nominal_method.generic_parameter_list.should be_nil
      nominal_forall = nominal_method.callable_forall_list.not_nil!
      nominal_forall_node = snapshot.resolve(nominal_forall)
      nominal_forall_node.kind.should eq(AdamasV2::SyntaxNodeKind::ForallTypeParameterList)
      nominal_forall_node.children.map { |ref| snapshot.tree_for(nominal_forall.source_ref.unit_key).resolve(ref).name.not_nil! }.should eq(["U"])
      nominal_signature = snapshot.resolve(nominal_method.signature.not_nil!)
      nominal_signature.children.last.should eq(nominal_forall.source_ref.node_ref)
      nominal_method.project_source_capture_event_ordinal.should be > nominal_owner.project_source_capture_event_ordinal
      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      unknowns = inventory.unknowns
      unknowns.size.should eq(1)
      unknowns.first.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook)
      unknowns.first.node.source_ref.should eq(root_call.call.source_ref)

      stale_forall = root_forall
      workspace.write("root.cr", "def replacement(value : ::Int32) : ::Int32\n  value\nend\n")
      recaptured = project_declaration_inventory_capture(workspace)
      fresh_snapshot = project_declaration_inventory_snapshot(recaptured)
      expect_raises(ArgumentError) { fresh_snapshot.resolve(stale_forall) }
    ensure
      workspace.remove
    end
  end

  it "retains explicit-self receiver facts without charging callable events to the legacy budget" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        class ReceiverBox
          def self.f(value : Int32) : Int32
            value
          end
          def first : Int32
            1
          end
          def second : Int32
            2
          end
        end
        CR
      parsed = project_declaration_inventory_capture(workspace)
      captured = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, project_declaration_inventory_budget(1_i64))
      captured.should be_a(AdamasV2::ProjectHirSourceSnapshot)
      snapshot = captured.as(AdamasV2::ProjectHirSourceSnapshot)
      inventory = project_declaration_inventory_for(snapshot)

      owner_event = inventory.events.find { |event| event.name == "ReceiverBox" }.not_nil!
      explicit_self = inventory.events.find { |event| event.name == "f" }.not_nil!
      owner_slot = snapshot.nominal_index.slot_for_declaration(owner_event.source_ref).not_nil!
      explicit_self.callable_owner_category.should eq(AdamasV2::ProjectDeclarationCallableOwnerCategory::Nominal)
      explicit_self.receiver_category.should eq(AdamasV2::ProjectDeclarationReceiverCategory::ExplicitSelf)
      explicit_self.visibility.should eq(AdamasV2::ProjectDeclarationVisibility::Public)
      explicit_self.lexical_owner.not_nil!.source_ref.should eq(owner_event.source_ref)
      explicit_self.lexical_owner_namespace.should eq(owner_slot.namespace_ref)
      receiver = explicit_self.receiver.not_nil!
      snapshot.resolve(receiver).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
      snapshot.resolve(explicit_self.declaration).kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
      inventory.events.size.should eq(4)
      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Complete)
      inventory.unknowns.size.should eq(0)
      # max_events continues to count only the one legacy nominal event.
      snapshot.nominal_index.events.size.should eq(1)
    ensure
      workspace.remove
    end
  end

  it "replays reopened generic owners and overload candidates inline at require without changing legacy ordinals" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        module InventoryOuter
          class Box(T)
            def read : T
              1
            end
          end
        end
        require "./child"
        module InventoryOuter
          class Box(T)
            private def read(value : T) : T
              value
            end
          end
        end
        def typed_root(value : Int32) : Int32
          value
        end
        def untyped_root
        end
        CR
      workspace.write("child.cr", <<-CR)
        module InventoryOuter
          class Box(T)
            def read(value : T, fallback : T) : T
              value
            end
          end
        end
        CR

      parsed = project_declaration_inventory_capture(workspace)
      snapshot = project_declaration_inventory_snapshot(parsed)
      inventory = project_declaration_inventory_for(snapshot)
      reads = inventory.events.select { |event| event.name == "read" }
      reads.size.should eq(3)
      reads.map(&.syntax_kind).should eq([AdamasV2::SyntaxNodeKind::MethodDef] * 3)
      reads.map(&.callable_owner_category).should eq([AdamasV2::ProjectDeclarationCallableOwnerCategory::Nominal] * 3)
      reads.map(&.receiver_category).should eq([AdamasV2::ProjectDeclarationReceiverCategory::ImplicitSelf] * 3)
      reads.each do |event|
        snapshot.resolve(event.declaration).kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
      end
      reads.map(&.project_full_source_event_ordinal).should eq([2_i64, 6_i64, 9_i64])
      reads.map(&.full_source_event_ordinal).should eq([2, 2, 6])
      reads.map(&.visibility).should eq([
        AdamasV2::ProjectDeclarationVisibility::Public,
        AdamasV2::ProjectDeclarationVisibility::Public,
        AdamasV2::ProjectDeclarationVisibility::Private,
      ])
      reads[0].lexical_owner_namespace.should eq(reads[1].lexical_owner_namespace)
      reads[1].lexical_owner_namespace.should eq(reads[2].lexical_owner_namespace)

      boxes = inventory.events.select { |event| event.name == "Box" }
      boxes.size.should eq(3)
      boxes.each do |event|
        snapshot.resolve(event.declaration).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
        parameter_list = event.generic_parameter_list.not_nil!
        snapshot.resolve(parameter_list).kind.should eq(AdamasV2::SyntaxNodeKind::TypeParameterList)
      end
      inventory.events.map(&.name).should eq([
        "InventoryOuter", "Box", "read", "InventoryOuter", "Box", "read",
        "InventoryOuter", "Box", "read", "typed_root", "untyped_root",
      ])
      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Complete)
      inventory.unknowns.size.should eq(0)
      inventory.events.size.should eq(11)
      inventory.events.map(&.syntax_kind).should eq([
        AdamasV2::SyntaxNodeKind::ModuleDef,
        AdamasV2::SyntaxNodeKind::ClassDef,
        AdamasV2::SyntaxNodeKind::MethodDef,
        AdamasV2::SyntaxNodeKind::ModuleDef,
        AdamasV2::SyntaxNodeKind::ClassDef,
        AdamasV2::SyntaxNodeKind::MethodDef,
        AdamasV2::SyntaxNodeKind::ModuleDef,
        AdamasV2::SyntaxNodeKind::ClassDef,
        AdamasV2::SyntaxNodeKind::MethodDef,
        AdamasV2::SyntaxNodeKind::FunctionDef,
        AdamasV2::SyntaxNodeKind::MethodDef,
      ])
      inventory.events.map(&.project_full_source_event_ordinal).should eq([0_i64, 1_i64, 2_i64, 4_i64, 5_i64, 6_i64, 7_i64, 8_i64, 9_i64, 10_i64, 11_i64])

      # The old nominal event stream and both legacy ordinal fields remain byte-for-byte stable.
      snapshot.nominal_index.events.map(&.project_event_ordinal).should eq([0_i64, 1_i64, 3_i64, 4_i64, 5_i64, 6_i64])
      snapshot.nominal_index.events.map(&.source_event_ordinal).should eq([0, 1, 0, 1, 3, 4])

      exposed = inventory.events
      exposed.clear
      inventory.events.size.should eq(11)
    ensure
      workspace.remove
    end
  end

  it "marks root declaration-scope multi-assignment syntax Partial" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("root.cr", "root_left, root_right = 1, 2\n")
      parsed = project_declaration_inventory_capture(workspace)
      snapshot = project_declaration_inventory_snapshot(parsed)
      inventory = project_declaration_inventory_for(snapshot)
      tree = snapshot.tree_for(parsed.sources.root)
      multi_assignments = tree.nodes.select(&.kind.multi_assign?)

      multi_assignments.size.should eq(1)
      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      unknowns = inventory.unknowns
      unknowns.size.should eq(1)
      unknown = unknowns.first
      unknown.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax)
      source_ref = unknown.node.source_ref
      source_ref.unit_key.should eq(parsed.sources.root)
      source_ref.source_revision.id.should eq(parsed.sources.units[parsed.sources.root].revision.id)
      source_ref.node_ref.should eq(multi_assignments.first.ref)
    ensure
      workspace.remove
    end
  end

  it "keeps a direct nominal-body instance-variable assignment behind an Unknown barrier" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("root.cr", "class Counter\n  @value = 1\nend\n")
      parsed = project_declaration_inventory_capture(workspace)
      snapshot = project_declaration_inventory_snapshot(parsed)
      inventory = project_declaration_inventory_for(snapshot)
      tree = snapshot.tree_for(parsed.sources.root)
      assignment = tree.nodes.find(&.kind.assign?).not_nil!

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      unknowns = inventory.unknowns
      assignment_unknowns = unknowns.select { |unknown| unknown.node.source_ref.node_ref == assignment.ref }
      assignment_unknowns.size.should eq(1)
      unknown = assignment_unknowns.first
      unknown.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax)
      unknown.node.source_ref.unit_key.should eq(parsed.sources.root)
      unknown.node.source_ref.source_revision.id.should eq(parsed.sources.units[parsed.sources.root].revision.id)
      unknowns.each do |item|
        item.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax)
      end
      inventory.events.size.should eq(1)
      inventory.events.first.syntax_kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      inventory.call_sites.should be_empty
    ensure
      workspace.remove
    end
  end

  it "keeps unresolved declaration-scope wrappers Partial while ignoring executable method calls" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        (setup)
        configure do
          1
        end
        true && setup
        def executable_body
          perform { 1 }
        end
        CR
      parsed = project_declaration_inventory_capture(workspace)
      snapshot = project_declaration_inventory_snapshot(parsed)
      inventory = project_declaration_inventory_for(snapshot)
      tree = snapshot.tree_for(parsed.sources.root)

      paren = tree.nodes.find(&.kind.expressions_paren?).not_nil!
      paren.children.size.should eq(1)
      paren_call = tree.resolve(paren.children.first)
      paren_call.kind.call?.should be_true
      paren_call.name.should eq("setup")

      configure_wrapper = tree.nodes.find do |node|
        node.kind.call_with_block? && tree.resolve(node.children.first).name == "configure"
      end.not_nil!
      compound = tree.nodes.find(&.kind.and?).not_nil!
      compound.children.size.should eq(2)
      compound_call = tree.resolve(compound.children.last)
      compound_call.kind.call?.should be_true
      compound_call.name.should eq("setup")

      tree.nodes.any? { |node| node.kind.method_def? && node.name == "executable_body" }.should be_true
      method_wrapper = tree.nodes.find do |node|
        node.kind.call_with_block? && tree.resolve(node.children.first).name == "perform"
      end.not_nil!
      method_call = tree.resolve(method_wrapper.children.first)

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      unknowns = inventory.unknowns
      unknowns.size.should eq(3)
      unknown_refs = unknowns.map(&.node.source_ref.node_ref)
      expected_refs = [paren_call.ref, configure_wrapper.ref, compound.ref]
      expected_refs.each do |expected_ref|
        unknown_refs.count { |actual_ref| actual_ref == expected_ref }.should eq(1)
      end
      unknowns.each do |unknown|
        source_ref = unknown.node.source_ref
        source_ref.unit_key.should eq(parsed.sources.root)
        source_ref.source_revision.id.should eq(parsed.sources.units[parsed.sources.root].revision.id)
      end
      unknowns.find { |unknown| unknown.node.source_ref.node_ref == paren_call.ref }.not_nil!.reason.should eq(
        AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook
      )
      unknowns.find { |unknown| unknown.node.source_ref.node_ref == configure_wrapper.ref }.not_nil!.reason.should eq(
        AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook
      )
      unknowns.find { |unknown| unknown.node.source_ref.node_ref == compound.ref }.not_nil!.reason.should eq(
        AdamasV2::ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax
      )
      unknown_refs.includes?(method_wrapper.ref).should be_false
      unknown_refs.includes?(method_call.ref).should be_false
    ensure
      workspace.remove
    end
  end

  it "keeps ordinary If call sites in the exact callable-body nondeclaration lane" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        def ready(value : Int32) : Bool
          value > 0
        end
        def choose(value : Int32) : Int32
          if ready(value)
            use_true(value)
          else
            use_false(value)
          end
        end
        CR
      parsed = project_declaration_inventory_capture(workspace)
      snapshot = project_declaration_inventory_snapshot(parsed)
      inventory = project_declaration_inventory_for(snapshot)

      choose = inventory.events.find { |event| event.name == "choose" }.not_nil!
      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Complete)
      inventory.unknowns.should be_empty
      calls = inventory.call_sites
      calls.map { |site| site.name.not_nil! }.sort.should eq([">", "ready", "use_false", "use_true"])
      ready = inventory.events.find { |event| event.name == "ready" }.not_nil!
      calls.each do |site|
        site.scope.should eq(AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan)
        expected_owner = site.name == ">" ? ready : choose
        site.enclosing_callable.not_nil!.source_ref.should eq(expected_owner.source_ref)
      end
      calls.map(&.source_capture_event_ordinal).uniq.size.should eq(calls.size)
      calls.each { |site| snapshot.resolve(site.call).kind.should eq(AdamasV2::SyntaxNodeKind::Call) }
    ensure
      workspace.remove
    end
  end

  it "keeps an unexpanded macro Partial inside an ordinary callable-body If" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("root.cr", "def macro_owner\n  if true\n    {% generated %}\n  end\nend\n")
      parsed = project_declaration_inventory_capture(workspace)
      parsed.parses.values.first.status.should eq(AdamasV2::ParseStatus::Complete)
      snapshot = project_declaration_inventory_snapshot(parsed)
      inventory = project_declaration_inventory_for(snapshot)
      tree = snapshot.tree_for(parsed.sources.root)
      macro_node = tree.nodes.find(&.kind.macro_expression?).not_nil!
      conditional_node = tree.nodes.find(&.kind.if?).not_nil!

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      unknowns = inventory.unknowns
      unknowns.count do |unknown|
        unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::UnexpandedMacro &&
          unknown.node.source_ref.node_ref == macro_node.ref
      end.should eq(1)
      unknowns.count do |unknown|
        unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::ConditionalDeclarationScope &&
          unknown.node.source_ref.node_ref == conditional_node.ref
      end.should eq(0)
      unknowns.map { |unknown| unknown.node.source_ref }.uniq.size.should eq(unknowns.size)

      unknowns.clear
      inventory.unknowns.size.should_not eq(0)
    ensure
      workspace.remove
    end
  end

  it "keeps root-If hooks guarded while callable-body If remains source-bound" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("child.cr", "def required_value\n  1\nend\n")
      workspace.write("root.cr", <<-CR)
        if true
          root_branch_call
          require "./child"
        end

        def owner
          if true
            body_branch_call
          end
        end
        CR
      parsed = project_declaration_inventory_capture(workspace)
      snapshot = project_declaration_inventory_snapshot(parsed)
      inventory = project_declaration_inventory_for(snapshot)
      tree = snapshot.tree_for(parsed.sources.root)
      root_if = tree.nodes.find do |node|
        node.kind.if? && node.span.start_byte == 0
      end.not_nil!
      body_if = tree.nodes.find do |node|
        node.kind.if? && node.span.start_byte > root_if.span.start_byte
      end.not_nil!

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      unknowns = inventory.unknowns
      unknowns.any? do |unknown|
        unknown.node.source_ref.node_ref == root_if.ref &&
          unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::ConditionalDeclarationScope
      end.should be_false
      unknowns.any? do |unknown|
        unknown.node.source_ref.node_ref == body_if.ref &&
          unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::ConditionalDeclarationScope
      end.should be_false
      require_node = tree.nodes.find(&.kind.require?).not_nil!
      unknowns.any? do |unknown|
        unknown.node.source_ref.node_ref == require_node.ref &&
          unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook
      end.should be_true
      calls = inventory.call_sites
      calls.map { |site| site.name.not_nil! }.sort.should eq(["body_branch_call", "root_branch_call"])
      root_call = calls.find { |site| site.name == "root_branch_call" }.not_nil!
      body_call = calls.find { |site| site.name == "body_branch_call" }.not_nil!
      root_call.enclosing_callable.should be_nil
      owner = inventory.events.find { |event| event.name == "owner" }.not_nil!
      body_call.enclosing_callable.not_nil!.source_ref.should eq(owner.source_ref)
    ensure
      workspace.remove
    end
  end

  it "captures a plain root runtime If as nondeclaration call sites" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        if true
          root_true_call
        else
          root_false_call
        end
        CR
      parsed = project_declaration_inventory_capture(workspace)
      snapshot = project_declaration_inventory_snapshot(parsed)
      inventory = project_declaration_inventory_for(snapshot)
      tree = snapshot.tree_for(parsed.sources.root)
      root_if = tree.nodes.find { |node| node.kind.if? && node.span.start_byte == 0 }.not_nil!

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Complete)
      inventory.unknowns.should be_empty
      calls = inventory.call_sites
      calls.map { |site| site.name.not_nil! }.sort.should eq(["root_false_call", "root_true_call"])
      calls.each do |site|
        site.scope.should eq(AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan)
        site.enclosing_callable.should be_nil
      end
      tree.resolve(root_if.ref).kind.if?.should be_true
    ensure
      workspace.remove
    end
  end

  it "keeps root-executable local assignments as unsupported through nested runtime Ifs" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("root.cr", <<-CR)
        if true
          root_value = 1
          if false
            nested_value = 2
          else
            3
          end
        else
          0
        end
        CR
      parsed = project_declaration_inventory_capture(workspace)
      snapshot = project_declaration_inventory_snapshot(parsed)
      inventory = project_declaration_inventory_for(snapshot)
      tree = snapshot.tree_for(parsed.sources.root)
      assignments = tree.nodes.select(&.kind.assign?).to_h { |node| {node.ref, node} }

      parsed.parses.values.first.status.should eq(AdamasV2::ParseStatus::Complete)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      assignments.size.should eq(2)
      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      inventory.unknowns.size.should eq(2)
      assignments.each_key do |ref|
        inventory.unknowns.any? do |unknown|
          unknown.node.source_ref.node_ref == ref &&
            unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::UnsupportedDeclarationSyntax
        end.should be_true
      end
      inventory.unknowns.any? do |unknown|
        unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::ConditionalDeclarationScope
      end.should be_false
    ensure
      workspace.remove
    end
  end

  it "rejects stale declaration handles at consumption and keeps failed capture outside the fact API" do
    workspace = ProjectDeclarationInventorySpecWorkspace.new
    begin
      workspace.write("root.cr", "def stale_candidate\nend\n")
      parsed_a = project_declaration_inventory_capture(workspace)
      snapshot_a = project_declaration_inventory_snapshot(parsed_a)
      inventory_a = project_declaration_inventory_for(snapshot_a)
      stale_handle = inventory_a.events.first.declaration

      workspace.write("root.cr", "def stale_candidate(value : Int32) : Int32\n  value\nend\n")
      parsed_b = project_declaration_inventory_capture(workspace)
      snapshot_b = project_declaration_inventory_snapshot(parsed_b)
      expect_raises(ArgumentError) { snapshot_b.resolve(stale_handle) }

      not_ready = AdamasV2::ParsedSourceSnapshot.new(
        parsed_b.sources,
        parsed_b.parses,
        parsed_b.diagnostics,
        AdamasV2::CompileReadiness::NotReady
      )
      rejected = AdamasV2::ProjectHirSourceSnapshot.capture(not_ready, project_declaration_inventory_budget)
      rejected.should be_a(AdamasV2::ProjectHirRejected)
      # Only a successfully captured snapshot can enter `from_snapshot`; rejection has no fact collection.
    ensure
      workspace.remove
    end
  end
end
