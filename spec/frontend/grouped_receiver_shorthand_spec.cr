require "../spec_helper"

private def grouped_receiver_shorthand_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("grouped-receiver-shorthand", "mem://grouped-receiver-shorthand/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def grouped_receiver_shorthand_descends_from?(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::NodeRef,
  target : AdamasV2::NodeRef,
) : Bool
  return true if root == target

  tree.resolve(root).children.any? do |child|
    grouped_receiver_shorthand_descends_from?(tree, child, target)
  end
end

private def grouped_receiver_shorthand_assert_binary!(
  expression : String,
  operator : String,
  slot : Int32,
  label : String,
) : Nil
  source = "class GroupedReceiverShorthand\n  def probe : Int32\n    #{expression}\n  end\nend\n"
  result = grouped_receiver_shorthand_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should be_nil
  tree = result.tree.not_nil!
  blocks = tree.nodes.select(&.kind.shorthand_block?)
  blocks.size.should eq(1), label

  expression_start = source.index(expression).not_nil!.to_i64
  expression_end = expression_start + expression.bytesize.to_i64
  group = tree.nodes.find do |node|
    node.kind.expressions_paren? && node.span.start_byte == expression_start && node.span.end_byte == expression_end
  end.not_nil!
  group.children.size.should eq(1), label
  binary = tree.resolve(group.children.first)
  binary.children.size.should eq(2), label
  if operator == "&&"
    binary.kind.should eq(AdamasV2::SyntaxNodeKind::And), label
  elsif operator == "||"
    binary.kind.should eq(AdamasV2::SyntaxNodeKind::Or), label
  else
    binary.kind.should eq(AdamasV2::SyntaxNodeKind::Call), label
    binary.call_form.should eq(AdamasV2::CallForm::Operator), label
    binary.name.should eq(operator), label
    name_span = binary.name_span.not_nil!
    String.new(tree.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq(operator), label
  end

  block = blocks.first
  block.span.start_byte.should eq(source.index("&.", expression_start.to_i32).not_nil!.to_i64), label
  body = tree.resolve(block.children.first)
  block.span.end_byte.should eq(body.span.end_byte), label
  selected_operand = tree.resolve(binary.children[slot])
  grouped_receiver_shorthand_descends_from?(tree, selected_operand.ref, block.ref).should be_true, label
  other_operand = tree.resolve(binary.children[1 - slot])
  grouped_receiver_shorthand_descends_from?(tree, other_operand.ref, block.ref).should be_false, label
end

private def grouped_receiver_shorthand_assert_complete!(
  source : String,
  label : String,
  expected_blocks : Int32,
) : AdamasV2::SyntaxTree
  result = grouped_receiver_shorthand_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should be_nil, label
  tree = result.tree.not_nil!
  blocks = tree.nodes.select(&.kind.shorthand_block?).sort_by(&.span.start_byte)
  blocks.size.should eq(expected_blocks), label
  tree.nodes.count(&.kind.implicit_block_receiver?).should eq(expected_blocks), label
  blocks.each do |block|
    block.children.size.should eq(1), label
    body = tree.resolve(block.children.first)
    block.span.end_byte.should eq(body.span.end_byte), label
  end
  tree
end

private def grouped_receiver_shorthand_sum_left!(
  tree : AdamasV2::SyntaxTree,
  group_ref : AdamasV2::NodeRef,
  label : String,
) : AdamasV2::SyntaxNode
  group = tree.resolve(group_ref)
  group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen), label
  group.children.size.should eq(1), label
  sum = tree.resolve(group.children.first)
  sum.kind.should eq(AdamasV2::SyntaxNodeKind::Call), label
  sum.call_form.should eq(AdamasV2::CallForm::Operator), label
  sum.name.should eq("+"), label
  sum.children.size.should eq(2), label
  tree.resolve(sum.children.first)
end

describe "grouped receiver shorthand binary ownership" do
  it "preserves the authorized receiver slot through either grouped operand of every measured binary operator" do
    operators = ["+", "-", "*", "//", "&", "<<", "<", "<=", ">", ">=", "==", "!=", "&&", "||"]
    operators.each do |operator|
      left = "(@values.map(&.positive?) #{operator} 0)"
      right = "(0 #{operator} @values.map(&.positive?))"
      grouped_receiver_shorthand_assert_binary!(left, operator, 0, "#{operator}-left")
      grouped_receiver_shorthand_assert_binary!(right, operator, 1, "#{operator}-right")
    end
  end

  it "preserves nested groups, multi-shorthand source order, and the target grouped assignment" do
    nested = "((@values.map(&.positive?)) + 0)"
    grouped_receiver_shorthand_assert_binary!(nested, "+", 0, "nested-group")
    continued = "(@values.map(&.positive?) &&\n      true)"
    grouped_receiver_shorthand_assert_binary!(continued, "&&", 0, "grouped-inner-continuation")

    multiple = "(@values.map(&.positive?) || @values.map(&.positive?))"
    source = "class GroupedReceiverShorthand\n  def probe(@values : Array(Int32)) : Int32\n    #{multiple}\n  end\nend\n"
    result = grouped_receiver_shorthand_parse(source, "multiple-shorthand-typed-ivar")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    blocks = result.tree.not_nil!.nodes.select(&.kind.shorthand_block?).sort_by(&.span.start_byte)
    blocks.size.should eq(2)
    blocks.map(&.span.start_byte).should eq([source.index("&.").not_nil!.to_i64, source.index("&.", source.index("&.").not_nil! + 2).not_nil!.to_i64])

    target = "@count = (@previous.try(&.count) || 0) + 1"
    target_source = "class LexScanContext\n  def increment\n    #{target}\n  end\nend\n"
    target_result = grouped_receiver_shorthand_parse(target_source, "lex-scan-target")
    target_result.status.should eq(AdamasV2::ParseStatus::Complete), target_result.issue.try(&.message)
    target_result.tree.not_nil!.nodes.count(&.kind.shorthand_block?).should eq(1)

    ["@values.map(&.positive?)+1", "@values.map(&.positive?)-1"].each_with_index do |signed, index|
      signed_source = "class GroupedReceiverShorthand\n  def probe\n    #{signed}\n  end\nend\n"
      signed_result = grouped_receiver_shorthand_parse(signed_source, "signed-integer-adjacency-#{index}")
      signed_result.status.should eq(AdamasV2::ParseStatus::Complete), signed_result.issue.try(&.message)
      signed_result.tree.not_nil!.nodes.count(&.kind.shorthand_block?).should eq(1)
    end

    signed_rhs = "class GroupedReceiverShorthand\n  def probe\n    @seed+1 * @values.map(&.positive?)\n  end\nend\n"
    signed_rhs_result = grouped_receiver_shorthand_parse(signed_rhs, "signed-token-product-rhs")
    signed_rhs_result.status.should eq(AdamasV2::ParseStatus::Complete), signed_rhs_result.issue.try(&.message)
    signed_rhs_result.tree.not_nil!.nodes.count(&.kind.shorthand_block?).should eq(1)
  end

  it "composes through an ordinary call argument and preserves its binary AST" do
    argument = "class GroupedReceiverShorthand\n  def probe\n    @values.tap((@values.map(&.positive?) + 0))\n  end\nend\n"
    tree = grouped_receiver_shorthand_assert_complete!(argument, "argument-expression", 1)
    tap = tree.nodes.find { |node| node.kind.call? && node.name == "tap" }.not_nil!
    tap.children.size.should eq(2)
    grouped = tree.resolve(tap.children.last)
    left = grouped_receiver_shorthand_sum_left!(tree, grouped.ref, "argument-expression")
    left.name.should eq("map")
    left.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
    grouped_receiver_shorthand_descends_from?(tree, left.ref, tree.nodes.find(&.kind.shorthand_block?).not_nil!.ref).should be_true
  end

  it "composes through a method parameter default and preserves its binary AST" do
    source = "class GroupedReceiverShorthand\n  def probe(@values : Array(Int32), fallback : Int32 = (@values.map(&.positive?) + 0))\n    0\n  end\nend\n"
    tree = grouped_receiver_shorthand_assert_complete!(source, "default-expression", 1)
    parameter = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::MethodParameter && node.name == "fallback" }.not_nil!
    default = tree.resolve(parameter.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    default.children.size.should eq(1)
    left = grouped_receiver_shorthand_sum_left!(tree, default.children.first, "default-expression")
    left.name.should eq("map")
    left.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
  end

  it "composes a grouped binary expression inside a nested shorthand body" do
    source = "class GroupedReceiverShorthand\n  def probe\n    @values.map(&.map((@values.map(&.positive?) + 0)))\n  end\nend\n"
    tree = grouped_receiver_shorthand_assert_complete!(source, "nested-body-expression", 2)
    outer_start = source.index("@values.map(&.map").not_nil!.to_i64
    outer = tree.nodes.find do |node|
      node.kind.call? && node.name == "map" && node.call_form == AdamasV2::CallForm::ReceiverParenthesizedShorthand && node.span.start_byte == outer_start
    end.not_nil!
    outer_block = tree.resolve(outer.children.last)
    outer_body = tree.resolve(outer_block.children.first)
    outer_body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    outer_body.name.should eq("map")
    outer_body.children.size.should eq(2)
    tree.resolve(outer_body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    inner = grouped_receiver_shorthand_sum_left!(tree, outer_body.children.last, "nested-body-expression")
    inner.name.should eq("map")
    inner.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
  end

  it "keeps numeric unary shorthand outside the admitted expression slice" do
    unary = "class GroupedReceiverShorthand\n  def probe\n    -(@values.map(&.positive?))\n  end\nend\n"
    result = grouped_receiver_shorthand_parse(unary, "numeric-unary-control")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  end

  it "keeps prefix Not as its existing admitted owner path" do
    source = "class GroupedReceiverShorthand\n  def probe\n    !(@values.map(&.positive?))\n  end\nend\n"
    result = grouped_receiver_shorthand_parse(source, "prefix-not-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)
    tree.nodes.count { |node| node.kind.to_s == "Not" }.should eq(1)
  end
end
