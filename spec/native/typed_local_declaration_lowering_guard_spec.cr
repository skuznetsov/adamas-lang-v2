require "spec"
require "../../src/adamas_v2"

describe AdamasV2::ScalarLowerer do
  it "does not create scalar IR for a syntax-complete typed local declaration" do
    source = "class TypedLocalLoweringGuard\n  def answer\n    value : Int32 = 42\n    value\n  end\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("typed-local-lowering-guard", "mem://typed-local/lowering", "root"),
      source.to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!

    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [declaration.ref], declaration.span)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    span = diagnostic.range.as(AdamasV2::SourceSpan)
    span.validate_for!(revision)
    span.start_byte.should eq(declaration.span.start_byte)
    span.end_byte.should eq(declaration.span.end_byte)
  end
end
