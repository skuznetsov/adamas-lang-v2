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
  it "preserves private and protected MacroDef barriers without inventing runtime declarations or bindings" do
    workspace = MacroDefinitionInventoryWorkspace.new
    begin
      workspace.write(<<-CR)
        private macro build(value)
          %buffer
          %buffer{index_probe(0)}
          {% for byte, i in values %}
            {{loop_template_call(byte, i)}}
          {% end %}
          def generated
            generated_call(value)
          end
          {{template_call(value)}}
        end

        {% begin %}{{ standalone_template_call() }}
        def generated_from_template
          generated_template_call()
        end
        {% end %}

        {% unless false %}{{ standalone_unless_call() }}
        def generated_from_unless
          generated_unless_call()
        end
        {% end %}

        macro bare_build
          def bare_generated
            bare_generated_call
          end
          {{bare_template_call}}
        end

        class MacroContainer
          protected macro build_member(*member_arg)
            def generated_member
              generated_member_call(member_arg)
            end
            {{template_member_call(member_arg)}}
          end

          member_arg

          def visible_method
            visible_method_call(1)
          end
        end

        def visible
          visible_call(1)
        end

        def macro_for_binder_probes
          byte
          i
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

      parse_diagnostics = parsed.diagnostics.map { |diagnostic| "#{diagnostic.phase}/#{diagnostic.code}: #{diagnostic.message}" }.join("\n")
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase), parse_diagnostics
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
      macro_nodes = tree.nodes.select(&.kind.macro_def?)
      macro_nodes.size.should eq(3)
      template_begin = tree.nodes.find { |node| node.kind.to_s == "MacroTemplateBegin" }.not_nil!
      template_begin.children.size.should eq(1)
      tree.resolve(template_begin.children.first).kind.macro_template_body?.should be_true
      tree.nodes.any? { |node| node.kind.call? && node.name == "standalone_template_call" }.should be_true
      template_unless = tree.nodes.find { |node| node.kind.to_s == "MacroTemplateUnless" }.not_nil!
      template_unless.children.size.should eq(2)
      tree.resolve(template_unless.children.first).kind.bool_literal?.should be_true
      tree.resolve(template_unless.children.last).kind.macro_template_body?.should be_true
      tree.nodes.any? { |node| node.kind.call? && node.name == "standalone_unless_call" }.should be_true
      tree.nodes.any? do |node|
        node.kind.in?(AdamasV2::SyntaxNodeKind::FunctionDef, AdamasV2::SyntaxNodeKind::MethodDef) &&
          node.name == "generated_from_template"
      end.should be_false
      root_macro = macro_nodes.find { |node| tree.resolve(node.children[0]).name == "build" }.not_nil!
      bare_macro = macro_nodes.find { |node| tree.resolve(node.children[0]).name == "bare_build" }.not_nil!
      member_macro = macro_nodes.find { |node| tree.resolve(node.children[0]).name == "build_member" }.not_nil!
      container = tree.nodes.find(&.kind.class_def?).not_nil!

      template_for_nodes = tree.nodes.select(&.kind.macro_template_for?)
      template_for_nodes.size.should eq(1)
      template_for = template_for_nodes.first
      template_for.children.size.should eq(4)
      binders = template_for.children[0, 2].map { |ref| tree.resolve(ref) }
      binders.map(&.name).should eq(["byte", "i"])
      binders.each { |binder| binder.kind.should eq(AdamasV2::SyntaxNodeKind::MacroTemplateForVariable) }
      iterable = tree.resolve(template_for.children[2])
      iterable.kind.var?.should be_true
      iterable.name.should eq("values")
      tree.nodes.any? { |node| node.kind.call? && node.name == "loop_template_call" }.should be_true
      tree.nodes.select(&.kind.macro_template_for_variable?).size.should eq(2)

      macro_vars = tree.nodes.select { |node| node.kind.macro_var? && node.name == "buffer" }
      macro_vars.size.should eq(2)
      indexed_macro_var = macro_vars.find { |node| !node.children.empty? }.not_nil!
      tree.resolve(indexed_macro_var.children.first).name.should eq("index_probe")

      root_wrapper = tree.nodes.find do |node|
        node.kind.visibility_modifier? && node.children == [root_macro.ref]
      end.not_nil!
      member_wrapper = tree.nodes.find do |node|
        node.kind.visibility_modifier? && node.children == [member_macro.ref]
      end.not_nil!
      root_wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
      member_wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Protected)

      # A macro parameter must not become a local in its surrounding nominal
      # body; the same spelling after the macro remains an implicit call.
      member_arg_probe = tree.nodes.find do |node|
        node.name == "member_arg" && node.span.start_byte > member_macro.span.end_byte
      end.not_nil!
      member_arg_probe.kind.call?.should be_true
      member_arg_probe.call_form.should eq(AdamasV2::CallForm::Implicit)

      inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
      unknowns = inventory.unknowns
      unknown_details = unknowns.map { |unknown| "#{unknown.reason} node=#{unknown.node.source_ref.node_ref.inspect}" }.join("\n")
      unknowns.size.should eq(6), unknown_details
      macro_unknowns = unknowns.select do |unknown|
        unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::UnexpandedMacro
      end
      macro_unknowns.size.should eq(5), unknown_details
      hook_unknowns = unknowns.select do |unknown|
        unknown.reason == AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook
      end
      hook_unknowns.size.should eq(1), unknown_details
      root_unknown = macro_unknowns.find { |unknown| unknown.node.source_ref.node_ref == root_macro.ref }.not_nil!
      root_unknown.lexical_owner.should be_nil
      bare_unknown = macro_unknowns.find { |unknown| unknown.node.source_ref.node_ref == bare_macro.ref }.not_nil!
      bare_unknown.lexical_owner.should be_nil
      member_unknown = macro_unknowns.find { |unknown| unknown.node.source_ref.node_ref == member_macro.ref }.not_nil!
      member_unknown.lexical_owner.not_nil!.source_ref.node_ref.should eq(container.ref)
      begin_unknown = macro_unknowns.find { |unknown| unknown.node.source_ref.node_ref == template_begin.ref }.not_nil!
      begin_unknown.lexical_owner.should be_nil
      unless_unknown = macro_unknowns.find { |unknown| unknown.node.source_ref.node_ref == template_unless.ref }.not_nil!
      unless_unknown.lexical_owner.should be_nil
      member_arg_unknown = hook_unknowns.first
      member_arg_unknown.node.source_ref.node_ref.should eq(member_arg_probe.ref)
      member_arg_unknown.lexical_owner.not_nil!.source_ref.node_ref.should eq(container.ref)

      event_names = inventory.events.map(&.name)
      ["MacroContainer", "visible_method", "visible", "macro_for_binder_probes"].each do |name|
        event_names.should contain(name)
      end
      ["build", "bare_build", "build_member", "generated", "bare_generated", "generated_member"].each do |name|
        event_names.should_not contain(name)
      end
      event_names.should_not contain("generated_from_template")
      event_names.should_not contain("generated_from_unless")

      call_names = inventory.call_sites.map(&.name)
      ["visible_method_call", "visible_call"].each do |name|
        call_names.should contain(name)
      end
      ["generated_call", "template_call", "bare_generated_call", "bare_template_call",
       "generated_member_call", "template_member_call", "loop_template_call", "values",
       "standalone_template_call", "generated_template_call", "standalone_unless_call",
       "generated_unless_call"].each do |name|
        call_names.should_not contain(name)
      end
      call_names.should_not contain("index_probe")
      ["byte", "i"].each { |name| call_names.should contain(name) }
      inventory.unknowns.any? { |item| item.reason == AdamasV2::ProjectDeclarationUnknownReason::UnvisitedDeclarationSyntax }.should be_false
      call_names.should contain("member_arg")
    ensure
      workspace.remove
    end
  end

  it "keeps standalone MacroTemplateFor effects opaque to source call inventory" do
    workspace = MacroDefinitionInventoryWorkspace.new
    begin
      workspace.write(<<-CR)
        {% for item in macro_for_header_probe() %}
          {{macro_for_body_probe(item)}}
        {% end %}

        visible_after_macro_for()
      CR
      provider = AdamasV2::FileSourceProvider.new(
        project_root: workspace.root,
        workspace_id: "macro-for-inventory-spec",
        resolution_root_id: "macro-for-inventory-spec-root"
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
      diagnostics = parsed.diagnostics.map { |diagnostic| "#{diagnostic.phase}/#{diagnostic.code}: #{diagnostic.message}" }.join("\n")
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase), diagnostics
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
      macro_for = tree.nodes.find(&.kind.macro_template_for?).not_nil!
      unknown = inventory.unknowns.find do |candidate|
        candidate.node.source_ref.node_ref == macro_for.ref
      end.not_nil!
      unknown.reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnexpandedMacro)

      call_names = inventory.call_sites.map(&.name)
      call_names.should contain("visible_after_macro_for")
      ["macro_for_header_probe", "macro_for_body_probe"].each do |name|
        call_names.should_not contain(name)
      end
    ensure
      workspace.remove
    end
  end
end
