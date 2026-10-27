require "spec"
require "../spec_helper"

private class MacroDefinitionGuardResolverSpy < AdamasV2::ScalarCallResolver
  getter calls : Array(String)

  def initialize
    @calls = [] of String
  end

  def resolve(name : String, argument_count : Int32, span : AdamasV2::SourceSpan) : AdamasV2::ScalarResolvedCall
    @calls << name
    raise AdamasV2::ScalarCallResolutionError.new(AdamasV2::NativeDiagnostic.new(
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall,
      "resolver must not observe an expression beneath an unexpanded MacroDef",
      span
    ))
  end
end

private def macro_definition_guard_parse(source : String, label : String) : Tuple(AdamasV2::SourceRevision, AdamasV2::SyntaxTree)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("macro-definition-native", "mem://macro-definition-native/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
  {revision, parsed.tree.not_nil!}
end

describe "MacroDef native guard" do
  it "reports an unexpanded effect for an empty macro beside an ordinary function" do
    source = <<-CR
      macro empty
      end

      def ordinary
        1
      end
    CR
    revision, tree = macro_definition_guard_parse(source, "empty-macro")
    macro_node = tree.nodes.find(&.kind.macro_def?).not_nil!
    tree.resolve(macro_node.children[0]).name.should eq("empty")
    tree.nodes.any? do |node|
      node.name == "ordinary" && node.kind.in?(AdamasV2::SyntaxNodeKind::FunctionDef, AdamasV2::SyntaxNodeKind::MethodDef)
    end.should be_true

    admission = AdamasV2::ProjectNativeMacroCallAdmission.for_revision(
      AdamasV2::PinnedCrystalProfileLock::TARGET
    )
    effects_refusal = admission.refusal_for_revision_effects(revision, tree)
    effects_refusal.should_not be_nil
    effects_refusal.not_nil!.downcase.should contain("unexpanded macro effects")
  end

  it "refuses a whole macro before resolving a template call or publishing partial IR" do
    source = <<-CR
      macro generated
        %buffer
        %buffer{index_probe(0)}
        {% for byte, i in values %}
          {{template_loop_call(byte, i)}}
        {% end %}
        {{template_call(1)}}
      end

      def ordinary
        1
      end
    CR
    revision, tree = macro_definition_guard_parse(source, "macro-template-call")
    macro_node = tree.nodes.find(&.kind.macro_def?).not_nil!
    tree.resolve(macro_node.children[0]).name.should eq("generated")
    macro_vars = tree.nodes.select { |node| node.kind.macro_var? && node.name == "buffer" }
    macro_vars.size.should eq(2)
    indexed_macro_var = macro_vars.find { |node| !node.children.empty? }.not_nil!
    tree.resolve(indexed_macro_var.children.first).name.should eq("index_probe")
    template_for = tree.nodes.find(&.kind.macro_template_for?).not_nil!
    template_for.children.size.should eq(4)
    template_for.children[0, 2].map { |ref| tree.resolve(ref).name }.should eq(["byte", "i"])
    loop_output = tree.nodes.find { |node| node.kind.macro_template_output? && node.span.start_byte > template_for.span.start_byte }.not_nil!
    tree.resolve(loop_output.children.first).name.should eq("template_loop_call")
    output = tree.nodes.find(&.kind.macro_template_output?).not_nil!
    tree.resolve(output.children.first).kind.call?.should be_true

    resolver = MacroDefinitionGuardResolverSpy.new
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [macro_node.ref],
      macro_node.span,
      call_resolver: resolver
    )
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    range = diagnostic.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(macro_node.span.start_byte)
    range.end_byte.should eq(macro_node.span.end_byte)
    resolver.calls.should be_empty
  end
end
