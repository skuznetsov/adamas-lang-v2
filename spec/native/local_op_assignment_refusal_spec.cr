require "spec"
require "../../src/adamas_v2"

private def local_op_assignment_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("local-op-assignment-native-guard", "mem://local-op-assignment-native/#{label}", "root"),
    source.to_slice
  )
end

describe AdamasV2::ScalarLowerer do
  it "keeps syntax-complete local compound assignments outside scalar IR" do
    {
      {"+=", "+", "plus"},
      {"-=", "-", "minus"},
      {"*=", "*", "multiply"},
    }.each do |operator, stem, label|
      source = "def update() : Int32\n  counter = 1\n  counter #{operator} 2\nend\n"
      revision = local_op_assignment_native_revision(source, label)
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

      tree = parsed.tree.not_nil!
      assignment = tree.nodes.find { |node| node.kind.op_assign? && node.name == stem }.not_nil!
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("counter")

      lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [assignment.ref], assignment.span)
      lowered.success?.should be_false
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      range = diagnostic.range.as(AdamasV2::SourceSpan)
      range.validate_for!(revision)
      range.start_byte.should eq(assignment.span.start_byte)
      range.end_byte.should eq(assignment.span.end_byte)
    end
  end
end
