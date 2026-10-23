require "../spec_helper"

private def self_value_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("self-value-expression", "mem://self-value-expression/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def self_value_complete(source : String, label : String) : AdamasV2::SyntaxTree
  result = self_value_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil, label
  result.tree.not_nil!
end

private def self_value_vars(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind.var? && node.name == "self" }
end

private def self_value_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  bytes = tree.revision.bytes
  String.new(bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

describe "self as an ordinary expression value" do
  it "publishes root self as a source-owned Var with the exact token span" do
    tree = self_value_complete("self\n", "root-self")
    values = self_value_vars(tree)
    values.size.should eq(1)
    value = values.first
    value.name.should eq("self")
    value.span.start_byte.should eq(0_i64)
    value.span.end_byte.should eq(4_i64)
    self_value_text(tree, value).should eq("self")
  end

  it "keeps method-body self separate from the explicit self receiver value" do
    source = "class SelfValueProbe\n  def value\n    self\n  end\n  def receiver\n    self.value\n  end\nend\n"
    tree = self_value_complete(source, "method-and-receiver")
    values = self_value_vars(tree)
    values.size.should eq(2)
    values.each do |value|
      value.name.should eq("self")
      self_value_text(tree, value).should eq("self")
    end

    receiver_call = tree.nodes.find { |node| node.kind.call? && node.name == "value" && !node.children.empty? }
    receiver_call.should_not be_nil
    receiver = tree.resolve(receiver_call.not_nil!.children.first)
    receiver.kind.var?.should be_true
    receiver.name.should eq("self")
    self_value_text(tree, receiver).should eq("self")
  end

  it "admits self as a named-call argument value" do
    tree = self_value_complete("consume(value: self)\n", "named-argument-value")
    values = self_value_vars(tree)
    values.size.should eq(1)
    self_value_text(tree, values.first).should eq("self")
    tree.nodes.any? { |node| node.kind.named_argument? }.should be_true
  end

  it "does not admit self as an assignment or formal parameter target" do
    {
      {"assignment-target", "self = 1\n"},
      {"formal-target", "def invalid(self : Int32)\nend\n"},
    }.each do |label, source|
      result = self_value_parse(source, label)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end

  it "records typed-local self as a known unsupported form accepted by Pin" do
    result = self_value_parse("self : Int32 = 1\n", "typed-local-self-gap")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  end

  it "does not classify a prefix identifier or quoted spelling as the self value" do
    source = "selfish\n\"self\"\n"
    tree = self_value_complete(source, "spelling-controls")
    self_value_vars(tree).should be_empty
    tree.nodes.any? { |node| node.kind.call? && node.name == "selfish" }.should be_true
    tree.nodes.any? { |node| node.kind.string_literal? }.should be_true
  end

  it "continues to reject an immediate pointerof self operand" do
    result = self_value_parse("pointerof(self)\n", "immediate-pointerof")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.issue.should_not be_nil
  end

  it "rejects a synthetic Var(self) whose source span spells a different token" do
    source = "Self\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("self-value-expression", "mem://self-value-expression/forged-source", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "self-value-forged-source")
    ref = AdamasV2::NodeRef.new(arena, 0_i64)
    node = AdamasV2::SyntaxNode.new(
      ref,
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SourceSpan.new(revision, 0_i64, 4_i64),
      "self",
      nil,
      [] of AdamasV2::NodeRef
    )

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, ref, [node])
    end
    error.message.should eq("Var nodes require a nonempty source-matching name and no children/value")
  end
end
