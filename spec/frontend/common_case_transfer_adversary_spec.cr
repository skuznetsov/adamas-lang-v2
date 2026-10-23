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

private def common_case_transfer_adversary_parent(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxNode?
  tree.nodes.find { |candidate| candidate.children.includes?(node.ref) }
end

private def common_case_transfer_adversary_assert_complete(
  source : String,
  label : String,
  transfer : String,
  outer_kind : AdamasV2::SyntaxNodeKind,
) : Nil
  result = common_case_transfer_adversary_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil
  tree = result.tree.not_nil!
  tree.root.should eq(result.root.not_nil!)

  expected_start = source.index(transfer).not_nil!.to_i64
  kind = transfer == "break" ? AdamasV2::SyntaxNodeKind::Break : AdamasV2::SyntaxNodeKind::Next
  transfer_node = tree.nodes.find do |node|
    node.kind == kind && node.span.start_byte == expected_start
  end.not_nil!
  transfer_node.span.end_byte.should eq(expected_start + transfer.bytesize)
  common_case_transfer_adversary_text(result.revision, transfer_node.span).should eq(transfer)

  current = transfer_node
  body = nil.as(AdamasV2::SyntaxNode?)
  while parent = common_case_transfer_adversary_parent(tree, current)
    if parent.kind == AdamasV2::SyntaxNodeKind::WhenBody
      body = parent
      break
    end
    current = parent
  end
  arm = common_case_transfer_adversary_parent(tree, body.not_nil!).not_nil!
  arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
  case_node = common_case_transfer_adversary_parent(tree, arm).not_nil!
  case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
  case_node.children.should contain(arm.ref)

  current = case_node
  outer = nil.as(AdamasV2::SyntaxNode?)
  while parent = common_case_transfer_adversary_parent(tree, current)
    if parent.kind == outer_kind
      outer = parent
      break
    end
    current = parent
  end
  outer = outer.not_nil!
  tree.nodes.any? do |node|
    node.kind == AdamasV2::SyntaxNodeKind::While &&
      node.span.start_byte <= outer.span.start_byte && node.span.end_byte >= outer.span.end_byte
  end.should be_true
  tree.nodes.any? do |node|
    node.kind == AdamasV2::SyntaxNodeKind::MethodDef &&
      node.span.start_byte <= outer.span.start_byte && node.span.end_byte >= outer.span.end_byte
  end.should be_true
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

  it "publishes a Case-arm Break nested in an if-condition host as syntax" do
    source = File.read(File.join(__DIR__, "fixtures/common_case/transfer_adversary/case-in-if-condition-break.cr"))
    common_case_transfer_adversary_assert_complete(source, "case-in-if-condition-break", "break", AdamasV2::SyntaxNodeKind::If)
  end

  it "publishes a Case-arm Next nested in an assignment RHS as syntax" do
    source = File.read(File.join(__DIR__, "fixtures/common_case/transfer_adversary/case-in-assignment-rhs-next.cr"))
    common_case_transfer_adversary_assert_complete(source, "case-in-assignment-rhs-next", "next", AdamasV2::SyntaxNodeKind::Assign)
  end
end
