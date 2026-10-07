require "../spec_helper"

private def empty_typed_array_native_revision(source : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("empty-typed-array-native", "mem://empty-typed-array/native", "root"),
    source.to_slice
  )
end

private def empty_typed_array_native_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "empty typed-array native refusal" do
  it "keeps a parsed ArrayLiteral outside scalar lowering at its exact source span" do
    source = "class EmptyTypedArrayNativeGuard\n  def value : Array\n    [] of Int32\n  end\nend\n"
    revision = empty_typed_array_native_revision(source)
    parsed = AdamasV2::Parser.new(revision).parse
    issue = parsed.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{parsed.status}, issue=#{issue}"

    tree = parsed.tree.not_nil!
    arrays = tree.nodes.select { |node| node.kind.to_s == "ArrayLiteral" }
    arrays.size.should eq(1)
    array = arrays.first
    empty_typed_array_native_text(revision, array.span).should eq("[] of Int32")

    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [array.ref], array.span)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
    rejected_span.validate_for!(revision)
    rejected_span.start_byte.should eq(array.span.start_byte)
    rejected_span.end_byte.should eq(array.span.end_byte)
  end

  it "keeps explicit-else block Unless typed-unsupported in scalar lowering" do
    source = "class EmptyTypedArrayUnlessNativeGuard\n  def value : Int32\n    unless true\n      1\n    else\n      2\n    end\n  end\nend\n"
    revision = empty_typed_array_native_revision(source)
    parsed = AdamasV2::Parser.new(revision).parse
    issue = parsed.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{parsed.status}, issue=#{issue}"

    tree = parsed.tree.not_nil!
    control = tree.nodes.find(&.kind.unless?).not_nil!
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [control.ref], control.span)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
    rejected_span.validate_for!(revision)
    rejected_span.start_byte.should eq(control.span.start_byte)
    rejected_span.end_byte.should eq(control.span.end_byte)
  end
end
