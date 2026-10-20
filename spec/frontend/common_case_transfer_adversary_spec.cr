require "../spec_helper"

private def common_case_transfer_adversary_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-case-transfer-adversary", "mem://case-transfer-adversary/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_case_transfer_adversary_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_case_transfer_adversary_assert_typed_refusal(
  source : String,
  label : String,
  transfer : String,
) : Nil
  result = common_case_transfer_adversary_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  issue.message.should eq("Break/Next is outside an admitted method body or callback body")
  expected_start = source.index(transfer).not_nil!.to_i64
  range = issue.range.as(AdamasV2::SourceSpan)
  range.start_byte.should eq(expected_start)
  range.end_byte.should eq(expected_start + transfer.bytesize)
  common_case_transfer_adversary_text(result.revision, range).should eq(transfer)
end

describe "Common Case transfer placement adversary" do
  it "keeps Case-arm Break and Next admitted inside a loop body" do
    source = File.read(File.join(__DIR__, "fixtures/common_case/transfer_adversary/authorized-case-arm-loop-transfers.cr"))
    result = common_case_transfer_adversary_parse(source, "authorized-case-arm-loop-transfers")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.root.should eq(result.root.not_nil!)
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    transfers = tree.nodes.select { |node| node.kind.break? || node.kind.next? }
    transfers.size.should eq(2)
    transfers.map { |node| common_case_transfer_adversary_text(tree.revision, node.span) }.sort.should eq(["break", "next"])
    transfers.each do |node|
      node.span.start_byte.should be >= case_node.span.start_byte
      node.span.end_byte.should be <= case_node.span.end_byte
    end
  end

  it "refuses Break in a Case nested in an if condition before publishing a tree" do
    source = File.read(File.join(__DIR__, "fixtures/common_case/transfer_adversary/case-in-if-condition-break.cr"))
    common_case_transfer_adversary_assert_typed_refusal(source, "case-in-if-condition-break", "break")
  end

  it "refuses Next in a Case nested in a local assignment RHS before publishing a tree" do
    source = File.read(File.join(__DIR__, "fixtures/common_case/transfer_adversary/case-in-assignment-rhs-next.cr"))
    common_case_transfer_adversary_assert_typed_refusal(source, "case-in-assignment-rhs-next", "next")
  end
end
