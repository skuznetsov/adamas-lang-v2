require "spec"
require "../../src/adamas_v2"

private def parenthesized_super_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("parenthesized-super-native", "mem://parenthesized-super-native/#{label}", "root"),
    source.to_slice
  )
end

private class ParenthesizedSuperResolverSpy < AdamasV2::ScalarCallResolver
  getter calls : Array(Tuple(String, Int32, AdamasV2::SourceSpan))

  def initialize
    @calls = [] of Tuple(String, Int32, AdamasV2::SourceSpan)
  end

  def resolve(name : String, argument_count : Int32, span : AdamasV2::SourceSpan) : AdamasV2::ScalarResolvedCall
    @calls << {name, argument_count, span}
    raise AdamasV2::ScalarCallResolutionError.new(AdamasV2::NativeDiagnostic.new(
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall,
      "test resolver observed an unknown target",
      span
    ))
  end
end

describe "parenthesized super native refusal" do
  it "refuses direct super Calls before resolver lookup in ordinary and visibility-wrapped methods" do
    sources = [
      "class C\n  def f\n    super(1)\n  end\nend\n",
      "class C\n  private def f\n    super(1)\n  end\nend\n",
      "class C\n  protected def f\n    super(1)\n  end\nend\n",
    ]

    sources.each_with_index do |source, index|
      revision = parenthesized_super_native_revision(source, "super-refusal-#{index}")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      call = tree.nodes.find! { |node| node.kind.call? && node.name == "super" }
      call.call_form.try(&.parenthesized_direct?).should eq(true)

      resolver = ParenthesizedSuperResolverSpy.new
      lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
        tree,
        [call.ref],
        call.span,
        call_resolver: resolver
      )

      lowered.success?.should be_false
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      range = diagnostic.range.as(AdamasV2::SourceSpan)
      range.start_byte.should eq(call.span.start_byte)
      range.end_byte.should eq(call.span.end_byte)
      resolver.calls.should be_empty
    end
  end

  it "keeps receiver super calls on the explicit-receiver refusal path" do
    source = "class C\n  def self.f(receiver : Int32) : Int32\n    receiver.super(1)\n  end\nend\n"
    revision = parenthesized_super_native_revision(source, "receiver-super-refusal")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    call = tree.nodes.find! { |node| node.kind.call? && node.name == "super" }
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)

    resolver = ParenthesizedSuperResolverSpy.new
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [call.ref],
      call.span,
      call_resolver: resolver
    )

    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("explicit receiver calls are outside the scalar slice")
    resolver.calls.should be_empty
  end

  it "preserves ordinary direct-call resolver behavior" do
    source = "class C\n  def f\n    ordinary(1)\n  end\nend\n"
    revision = parenthesized_super_native_revision(source, "ordinary-control")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    call = tree.nodes.find! { |node| node.kind.call? && node.name == "ordinary" }

    resolver = ParenthesizedSuperResolverSpy.new
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [call.ref],
      call.span,
      call_resolver: resolver
    )

    lowered.success?.should be_false
    lowered.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall)
    resolver.calls.size.should eq(1)
    name, argument_count, span = resolver.calls.first
    name.should eq("ordinary")
    argument_count.should eq(1)
    span.start_byte.should eq(call.span.start_byte)
    span.end_byte.should eq(call.span.end_byte)
  end
end
