require "spec"
require "../../src/adamas_v2"

private def generic_value_lowering_revision(source : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-value-native-guard", "mem://generic-value/native-guard", "root"),
    source.to_slice
  )
end

describe "generic value native lowering guard" do
  it "keeps both an application root and its constructor call outside scalar lowering" do
    source = "class Probe\n  def build : Set(Int64)\n    Set(Int64).new\n  end\nend\n"
    revision = generic_value_lowering_revision(source)
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    application = tree.nodes.find(&.kind.generic_application?).not_nil!
    constructor = tree.nodes.find { |node| node.kind.call? && node.name == "new" }.not_nil!

    {application, constructor}.each do |selected|
      lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [selected.ref], selected.span)
      lowered.success?.should be_false
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.validate_for!(revision)
      span.start_byte.should eq(selected.span.start_byte)
      span.end_byte.should eq(selected.span.end_byte)
    end
  end
end
