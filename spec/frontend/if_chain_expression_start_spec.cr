require "../spec_helper"

private def if_chain_expression_start_parse(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("if-chain-expression-start", "mem://if-chain-expression-start/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def if_chain_expression_start_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def if_chain_expression_start_assert_two_member_chain(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  label : String,
) : {AdamasV2::SyntaxNode, AdamasV2::SyntaxNode}
  chain = tree.nodes.select do |node|
    node.kind.if? && tree.if_chain_member?(node.ref)
  end
  chain.size.should eq(2), label
  root = chain.find { |node| if_chain_expression_start_text(revision, node.span).starts_with?("if ") }.not_nil!
  branch = chain.find { |node| if_chain_expression_start_text(revision, node.span).starts_with?("elsif ") }.not_nil!
  root.children.size.should eq(3), label
  branch.children.size.should eq(3), label
  root.children[2].should eq(branch.ref), label
  root_end = root.end_span.not_nil!
  branch_end = branch.end_span.not_nil!
  root_end.should eq(branch_end), label
  if_chain_expression_start_text(revision, root_end).should eq("end"), label
  root.span.end_byte.should eq(root_end.end_byte), label
  branch.span.end_byte.should eq(root_end.end_byte), label
  {root, branch}
end

describe "source-indexed If chains at expression starts" do
  it "authenticates an elsif chain in a direct call argument" do
    source = <<-CRYSTAL
      consume(if first
        1
      elsif second
        2
      else
        3
      end)
      CRYSTAL
    revision, parsed = if_chain_expression_start_parse(source, "direct-call-argument")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    root, _branch = if_chain_expression_start_assert_two_member_chain(tree, revision, "direct-call-argument")
    call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    call.children.should eq([root.ref])
  end

  it "authenticates an elsif chain in a parenthesized call argument" do
    source = <<-CRYSTAL
      consume((if first
        1
      elsif second
        2
      else
        3
      end))
      CRYSTAL
    revision, parsed = if_chain_expression_start_parse(source, "grouped-call-argument")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    root, branch = if_chain_expression_start_assert_two_member_chain(tree, revision, "grouped-call-argument")
    call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    call.children.size.should eq(1)
    group = tree.resolve(call.children.first)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    group.children.should eq([root.ref])
    if_chain_expression_start_text(revision, root.span).starts_with?("if first").should be_true
    if_chain_expression_start_text(revision, branch.span).starts_with?("elsif second").should be_true
  end

  it "authenticates an elsif chain as a Case subject" do
    source = <<-CRYSTAL
      case if first
        1
      elsif second
        2
      else
        3
      end
      when 1
        10
      else
        20
      end
      CRYSTAL
    revision, parsed = if_chain_expression_start_parse(source, "case-subject")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    root, branch = if_chain_expression_start_assert_two_member_chain(tree, revision, "case-subject")
    case_node = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::Case }.not_nil!
    case_node.children.first.should eq(root.ref)
    if_chain_expression_start_text(revision, tree.resolve(root.children.first).span).should eq("first")
    if_chain_expression_start_text(revision, tree.resolve(branch.children.first).span).should eq("second")
  end

  it "authenticates an elsif chain nested in a parenthesized condition" do
    source = <<-CRYSTAL
      if (if first
        true
      elsif second
        false
      else
        false
      end)
        1
      else
        0
      end
      CRYSTAL
    revision, parsed = if_chain_expression_start_parse(source, "nested-condition")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    root, branch = if_chain_expression_start_assert_two_member_chain(tree, revision, "nested-condition")
    outer = tree.nodes.find do |node|
      node.kind.if? && node.ref != root.ref && node.ref != branch.ref &&
        if_chain_expression_start_text(revision, node.span).starts_with?("if (if first")
    end.not_nil!
    outer_condition = tree.resolve(outer.children.first)
    outer_condition.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    outer_condition.children.should eq([root.ref])
    if_chain_expression_start_text(revision, branch.children.map { |ref| tree.resolve(ref) }[0].span).should eq("second")
  end

  it "authenticates an elsif chain as a grouped left operand" do
    source = <<-CRYSTAL
      (if flag
        1
      elsif other
        2
      end) + 3
      CRYSTAL
    revision, parsed = if_chain_expression_start_parse(source, "grouped-left-operand")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    root, _branch = if_chain_expression_start_assert_two_member_chain(tree, revision, "grouped-left-operand")
    group = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::ExpressionsParen }.not_nil!
    group.children.should eq([root.ref])
    if_chain_expression_start_text(revision, group.span).should eq("(if flag\n  1\nelsif other\n  2\nend)")
  end

  it "authenticates an elsif chain after a binary operator" do
    source = <<-CRYSTAL
      1 + if flag
        2
      elsif other
        3
      end
      CRYSTAL
    revision, parsed = if_chain_expression_start_parse(source, "binary-right-operand")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    root, branch = if_chain_expression_start_assert_two_member_chain(tree, revision, "binary-right-operand")
    if_chain_expression_start_text(revision, root.span).starts_with?("if flag").should be_true
    if_chain_expression_start_text(revision, branch.span).starts_with?("elsif other").should be_true
  end

  it "does not let a postfix Return condition capture the enclosing elsif" do
    source = <<-CRYSTAL
      class ReturnPostfixChainProbe
        def run(first : Bool, second : Bool, third : Bool) : Int32
          if first
            return if second
          elsif third
            2
          else
            3
          end
        end
      end
      CRYSTAL
    revision, parsed = if_chain_expression_start_parse(source, "return-postfix-before-elsif")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    root, branch = if_chain_expression_start_assert_two_member_chain(tree, revision, "return-postfix-before-elsif")
    postfix = tree.nodes.find do |node|
      node.kind.if? && node.end_span.nil? && if_chain_expression_start_text(revision, node.span).starts_with?("return if second")
    end.not_nil!
    tree.if_chain_member?(postfix.ref).should be_false
    root.children[1].should eq(postfix.ref)
    root.children[2].should eq(branch.ref)
  end

  it "keeps a postfix If without an end separate from a following prefix chain" do
    source = <<-CRYSTAL
      class ChainPostfixProbe
        def run(first : Bool, second : Bool) : Int32
          if first
            value? if second
          elsif second
            2
          else
            3
          end
        end
      end
      CRYSTAL
    revision, parsed = if_chain_expression_start_parse(source, "postfix-before-chain")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    root, branch = if_chain_expression_start_assert_two_member_chain(tree, revision, "postfix-before-chain")
    postfix = tree.nodes.find do |node|
      node.kind.if? && node.end_span.nil? && if_chain_expression_start_text(revision, node.span).starts_with?("value? if second")
    end.not_nil!
    tree.if_chain_member?(postfix.ref).should be_false
    tree.if_chain_member?(root.ref).should be_true
    root.children[1].should eq(postfix.ref)
    root.children[2].should eq(branch.ref)
    if_chain_expression_start_text(revision, postfix.span).should eq("value? if second")
  end
end
