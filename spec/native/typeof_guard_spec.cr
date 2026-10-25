require "spec"
require "../spec_helper"

private class TypeOfGuardResolverSpy < AdamasV2::ScalarCallResolver
  getter calls : Array(String)

  def initialize
    @calls = [] of String
  end

  def resolve(name : String, argument_count : Int32, span : AdamasV2::SourceSpan) : AdamasV2::ScalarResolvedCall
    @calls << name
    raise AdamasV2::ScalarCallResolutionError.new(AdamasV2::NativeDiagnostic.new(
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall,
      "resolver must not observe an expression beneath unmodeled TypeOf",
      span
    ))
  end
end

private def typeof_guard_assert_whole_node_refused(source : String, label : String) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typeof-native", "mem://typeof-native/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  tree = parsed.tree.not_nil!
  wrappers = tree.nodes.select { |node| node.kind.to_s == "TypeOf" }
  wrappers.size.should eq(1), label
  wrapper = wrappers.first
  wrapper.children.size.should eq(1), label
  tree.resolve(wrapper.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Call), label

  admission = AdamasV2::ProjectNativeMacroCallAdmission.for_revision(
    AdamasV2::PinnedCrystalProfileLock::TARGET
  )
  admission.refusal_for_revision_effects(revision, tree).should eq(
    "native macro admission cannot model compile-time TypeOf operands"
  ), label

  resolver = TypeOfGuardResolverSpy.new
  lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
    tree,
    [wrapper.ref],
    wrapper.span,
    call_resolver: resolver
  )
  lowered.success?.should be_false, label
  lowered.tree.should be_nil, label
  diagnostic = lowered.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), label
  range = diagnostic.range.as(AdamasV2::SourceSpan)
  range.start_byte.should eq(wrapper.span.start_byte), label
  range.end_byte.should eq(wrapper.span.end_byte), label
  resolver.calls.should be_empty, label
end

describe "TypeOf native guard" do
  it "refuses the entire wrapper before resolving calls or publishing partial IR" do
    typeof_guard_assert_whole_node_refused("typeof(hidden_call())\n", "expression-wrapper")
    typeof_guard_assert_whole_node_refused(
      "def typed(value : typeof(hidden_call()))\n  1\nend\n",
      "type-slot-wrapper"
    )
  end
end
