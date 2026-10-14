require "spec"
require "../../src/adamas_v2"

private def local_op_lowering_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("local-op-lowering", "mem://local-op-lowering/#{label}", "root"),
    source.to_slice
  )
end

describe AdamasV2::ScalarLowerer do
  it "lowers bound local compound assignments through the public parser and lowerer" do
    {
      {"+=", "add"},
      {"-=", "subtract"},
      {"*=", "multiply"},
    }.each do |operator, label|
      source = "counter = 1\ncounter #{operator} 2\n"
      revision = local_op_lowering_revision(source, label)
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

      lowered = AdamasV2::ScalarLowerer.new(revision).lower(parsed.tree.not_nil!)
      lowered.success?.should be_true, lowered.diagnostic.try(&.message)
      lowered.tree.should_not be_nil
    end
  end
end
