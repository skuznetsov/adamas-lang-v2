require "spec"
require "../../src/adamas_v2"

private def named_call_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("named-call-native-refusal", "mem://named-call-native-refusal/#{label}", "root"),
    source.to_slice
  )
end

private class NamedCallNativeResolverSpy < AdamasV2::ScalarCallResolver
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

describe AdamasV2::ScalarLowerer do
  it "refuses a named child on the enclosing Call before resolver, arity, or value lowering" do
    source = <<-CRYSTAL
      class NamedNativeRefusalProbe
        def run
          missing(key: '!')
        end
      end
      CRYSTAL
    revision = named_call_native_revision(source, "named-before-resolution")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    call = tree.nodes.find! { |node| node.kind.call? && node.name == "missing" }
    call.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["NamedArgument"])

    resolver = NamedCallNativeResolverSpy.new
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
    span = diagnostic.range.as(AdamasV2::SourceSpan)
    span.start_byte.should eq(call.span.start_byte)
    span.end_byte.should eq(call.span.end_byte)
    resolver.calls.should be_empty
  end

  it "preserves positional unknown-target resolution through the injected resolver" do
    source = <<-CRYSTAL
      class NamedNativePositionalControl
        def run
          missing(1)
        end
      end
      CRYSTAL
    revision = named_call_native_revision(source, "positional-resolution-control")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    call = tree.nodes.find! { |node| node.kind.call? && node.name == "missing" }

    resolver = NamedCallNativeResolverSpy.new
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [call.ref],
      call.span,
      call_resolver: resolver
    )

    lowered.success?.should be_false
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall)
    diagnostic.message.should eq("test resolver observed an unknown target")
    resolver.calls.size.should eq(1)
    name, argument_count, resolver_span = resolver.calls.first
    name.should eq("missing")
    argument_count.should eq(1)
    resolver_span.start_byte.should eq(call.span.start_byte)
    resolver_span.end_byte.should eq(call.span.end_byte)
  end
end
