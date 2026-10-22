require "../spec_helper"

private def receiver_op_assignment_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-op-assignment-spec", "mem://receiver-op-assignment/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def expect_receiver_op_assignment_unsupported(source : String, label : String) : Nil
  result = receiver_op_assignment_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil

  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  span = issue.range.as(AdamasV2::SourceSpan)
  span.validate_for!(result.revision)
  operator_start = source.index("+=").not_nil!.to_i64
  span.start_byte.should eq(operator_start)
  span.end_byte.should eq(operator_start + 2)
end

describe "receiver property compound-assignment classification" do
  it "keeps a nominal method receiver property outside the published syntax tree" do
    source = "class ReceiverOpAssignmentProbe\n  def update(frame : Frame) : Int32\n    frame.next_require += 1\n  end\nend\n"
    expect_receiver_op_assignment_unsupported(source, "nominal-method")
  end

  it "keeps the same receiver-property boundary inside an until body" do
    source = "class ReceiverOpAssignmentProbe\n  def update(frame : Frame, stop : Bool) : Int32\n    until stop\n      frame.next_require += 1\n      break\n    end\n    0\n  end\nend\n"
    expect_receiver_op_assignment_unsupported(source, "until-body")
  end

  it "preserves the established unbound-call invalid-target guard" do
    source = "missing += )"
    result = receiver_op_assignment_parse(source, "unbound-call-target")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil

    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(result.revision)
    operator_start = source.index("+=").not_nil!.to_i64
    span.start_byte.should eq(operator_start)
    span.end_byte.should eq(operator_start + 2)
  end
end
