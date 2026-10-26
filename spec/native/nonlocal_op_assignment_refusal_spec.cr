require "../spec_helper"

private def nonlocal_op_assignment_refusal_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "nonlocal-op-assignment-refusal",
      "mem://nonlocal-op-assignment-refusal/#{label}",
      "root"
    ),
    source.to_slice
  )
end

describe "nonlocal compound-assignment native refusal" do
  it "refuses instance, class, and ordinary index targets before visiting the RHS" do
    {
      {"instance-variable", "def update\n  @counter += helper()\nend\n", AdamasV2::SyntaxNodeKind::InstanceVariable},
      {"class-variable", "class CompoundAssignmentProfile\n  @@counter += helper()\nend\n", AdamasV2::SyntaxNodeKind::ClassVariable},
      {"index-read", "def update(items : Array(Int32), cursor : Int32) : Int32\n  items[cursor] += helper()\nend\n", AdamasV2::SyntaxNodeKind::Call},
      {"receiver-property", "def update(frame : Frame) : Int32\n  frame.depth += helper()\nend\n", AdamasV2::SyntaxNodeKind::Call},
    }.each do |label, source, expected_target_kind|
      revision = nonlocal_op_assignment_refusal_revision(source, label)
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      assignment = tree.nodes.find(&.kind.op_assign?).not_nil!
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(expected_target_kind)
      if target.kind.call?
        expected_call_form = if label == "index-read"
                               AdamasV2::CallForm::IndexRead
                             else
                               AdamasV2::CallForm::Receiver
                             end
        target.call_form.should eq(expected_call_form)
      end
      rhs = tree.resolve(assignment.children.last)
      rhs.kind.call?.should be_true
      rhs.name.should eq("helper")

      lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [assignment.ref], assignment.span)
      lowered.success?.should be_false
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("syntax node is outside the scalar slice")
      rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
      rejected_span.validate_for!(revision)
      rejected_span.start_byte.should eq(assignment.span.start_byte)
      rejected_span.end_byte.should eq(assignment.span.end_byte)
    end
  end
end
