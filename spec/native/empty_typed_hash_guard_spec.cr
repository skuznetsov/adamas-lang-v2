require "../spec_helper"

private def empty_typed_hash_native_revision(source : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("empty-typed-hash-native", "mem://empty-typed-hash/native", "root"),
    source.to_slice
  )
end

private def empty_typed_hash_native_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "empty typed-hash native refusal" do
  it "keeps a parsed empty typed hash outside scalar lowering at its exact span" do
    source = "class EmptyTypedHashNativeGuard\n  def value : Int32\n    {} of Int32 => String\n  end\nend\n"
    revision = empty_typed_hash_native_revision(source)
    parsed = AdamasV2::Parser.new(revision).parse
    issue = parsed.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{parsed.status}, issue=#{issue}"

    tree = parsed.tree.not_nil!
    hashes = tree.nodes.select { |node| node.kind.to_s == "HashLiteral" }
    hashes.size.should eq(1)
    hash = hashes.first
    hash_text = empty_typed_hash_native_text(revision, hash.span)
    hash_text.should eq("{} of Int32 => String")

    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [hash.ref], hash.span)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
    rejected_span.validate_for!(revision)
    rejected_span.start_byte.should eq(hash.span.start_byte)
    rejected_span.end_byte.should eq(hash.span.end_byte)
  end
end
