require "../spec_helper"

describe "typed Proc-literal parser RED" do
  it "publishes a simple typed Proc argument" do
    source = "class ProcLiteralRed\n  def parse\n    consume(->(x : Int32) { x })\n  end\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("proc-literal-runtime-red", "mem://proc-literal-runtime-red/simple", "root"),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision).parse

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    result.tree.should_not be_nil
  end

  it "publishes the two existing arithmetic callback shapes" do
    source = "class ProcLiteralRed\n  def parse\n    NominalArithmeticParser.new(\n      @session,\n      ->(context : StatementContext, grant : IndexWriteStatementGrant?) { parse_atom_with_postfix(context, grant) },\n      ->(receiver : NodeRef, context : StatementContext, grant : IndexWriteStatementGrant?) { parse_receiver_postfix(receiver, context, grant) }\n    )\n  end\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("proc-literal-runtime-red", "mem://proc-literal-runtime-red/nominal-arithmetic-callbacks", "root"),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision).parse

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    result.tree.should_not be_nil
  end
end
