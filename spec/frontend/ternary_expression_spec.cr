require "../spec_helper"

private TERNARY_RED_FIXTURE_DIR = File.expand_path(
  "fixtures/parser_source_span_full_file",
  __DIR__
)

private def parse_ternary_red_source(source : String, label : String)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("ternary-red-#{label}", "mem://ternary-red/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def parse_ternary_red_fixture(stem : String)
  source = File.read(File.join(TERNARY_RED_FIXTURE_DIR, "#{stem}.cr"))
  {source, parse_ternary_red_source(source, stem)}
end

private def ternary_red_slice(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def ternary_red_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind.to_s == "Ternary" }
end

private def expect_ternary_red_node(
  tree : AdamasV2::SyntaxTree,
  source : String,
  expression : String,
  expected_children : Array(String),
) : AdamasV2::SyntaxNode
  node = ternary_red_nodes(tree).find { |candidate| ternary_red_slice(source, candidate.span) == expression }
  node.should_not be_nil
  ternary = node.not_nil!
  ternary.children.size.should eq(3)
  ternary_red_slice(source, ternary.span).should eq(expression)
  ternary.children.map { |ref| ternary_red_slice(source, tree.resolve(ref).span) }.should eq(expected_children)
  ternary
end

private def expect_complete_ternary_red_fixture(stem : String)
  source, result = parse_ternary_red_fixture(stem)
  diagnostic = if issue = result.issue
                 span = issue.range.as(AdamasV2::SourceSpan)
                 "status=#{result.status} issue=#{issue.code} span=[#{span.start_byte},#{span.end_byte}) bytes=#{ternary_red_slice(source, span).inspect}"
               else
                 "status=#{result.status}"
               end
  result.status.should eq(AdamasV2::ParseStatus::Complete), diagnostic
  {source, result.tree.not_nil!}
end

describe "Ternary expression parser RED" do
  it "preserves measured precedence, nested association, grouping, and newline spans" do
    source, tree = expect_complete_ternary_red_fixture("ternary_operator_matrix")
    nodes = ternary_red_nodes(tree)
    nodes.size.should eq(10)

    precedence = expect_ternary_red_node(
      tree, source, "left || right ? limit > 0 : false",
      ["left || right", "limit > 0", "false"]
    )
    tree.resolve(precedence.children[0]).kind.to_s.should eq("Or")

    false_root = expect_ternary_red_node(
      tree, source, "first ? true : second ? false : true",
      ["first", "true", "second ? false : true"]
    )
    false_nested = expect_ternary_red_node(
      tree, source, "second ? false : true", ["second", "false", "true"]
    )
    tree.resolve(false_root.children[2]).ref.should eq(false_nested.ref)

    true_root = expect_ternary_red_node(
      tree, source, "first ? second ? true : false : true",
      ["first", "second ? true : false", "true"]
    )
    true_nested = expect_ternary_red_node(
      tree, source, "second ? true : false", ["second", "true", "false"]
    )
    tree.resolve(true_root.children[1]).ref.should eq(true_nested.ref)

    grouped = expect_ternary_red_node(
      tree, source, "first ? (second ? true : false) : false",
      ["first", "(second ? true : false)", "false"]
    )
    paren = tree.resolve(grouped.children[1])
    paren.kind.to_s.should eq("ExpressionsParen")
    paren.children.size.should eq(1)
    grouped_nested = tree.resolve(paren.children.first)
    grouped_nested.kind.to_s.should eq("Ternary")
    ternary_red_slice(source, grouped_nested.span).should eq("second ? true : false")
    grouped_nested.children.size.should eq(3)
    grouped_nested.children.map { |ref| ternary_red_slice(source, tree.resolve(ref).span) }.should eq(
      ["second", "true", "false"]
    )

    expect_ternary_red_node(
      tree, source, "flag ?\n      true : false", ["flag", "true", "false"]
    )
    expect_ternary_red_node(
      tree, source, "flag ? true\n    : false", ["flag", "true", "false"]
    )
    expect_ternary_red_node(
      tree, source, "flag ? true :\n      false", ["flag", "true", "false"]
    )
  end

  it "keeps nullable IsA type punctuation inside the condition" do
    source, tree = expect_complete_ternary_red_fixture("is_a_nullable_ternary")
    ternary = expect_ternary_red_node(
      tree, source, "value.is_a?(Item?) ? true : false",
      ["value.is_a?(Item?)", "true", "false"]
    )
    condition = tree.resolve(ternary.children[0])
    condition.kind.to_s.should eq("IsAPredicate")
    condition.children.size.should eq(2)
    tree.resolve(condition.children[1]).kind.to_s.should eq("NilableType")
  end

  it "parses receiver-free production arms" do
    source, receiver_free = expect_complete_ternary_red_fixture("ternary_production_arms_receiver_free")
    receiver_free_ternary = expect_ternary_red_node(
      receiver_free, source,
      "outcome.is_a?(NominalInventoryCollected) ? outcome.inventory : nil",
      ["outcome.is_a?(NominalInventoryCollected)", "outcome.inventory", "nil"]
    )
    receiver_free_condition = receiver_free.resolve(receiver_free_ternary.children[0])
    receiver_free_condition.kind.to_s.should eq("IsAPredicate")
  end

  it "preserves the zero-ternary typed-self header control" do
    header_source, header_control = expect_complete_ternary_red_fixture("ternary_typed_self_owner")
    ternary_red_nodes(header_control).should be_empty
    collect_methods = header_control.nodes.select do |node|
      node.kind.method_def? && node.name == "collect"
    end
    collect_methods.size.should eq(2)
    header_control.resolve(collect_methods[0].children.first).kind.to_s.should eq("MethodSignature")
    header_control.resolve(collect_methods[1].children.first).kind.to_s.should eq("MethodSelfReceiver")
    header_source.should contain("def self.collect")
  end

  it "parses exact typed-self production arms" do
    production_source, production = expect_complete_ternary_red_fixture("ternary_nominal_inventory_production")
    production_methods = production.nodes.select do |node|
      node.kind.method_def? && node.name == "collect"
    end
    production_methods.size.should eq(1)
    production.resolve(production_methods.first.children.first).kind.to_s.should eq("MethodSelfReceiver")
    production_ternary = expect_ternary_red_node(
      production, production_source,
      "outcome.is_a?(NominalInventoryCollected) ? outcome.inventory : nil",
      ["outcome.is_a?(NominalInventoryCollected)", "outcome.inventory", "nil"]
    )
    production.resolve(production_ternary.children[0]).kind.to_s.should eq("IsAPredicate")
  end

  it "composes through top-level and typed free-function expression entry points" do
    source = "true ? 1 : 2\ndef choose(flag : Bool) : Int32\n  flag ? 1 : 2\nend\n"
    source.bytesize.should eq(64)
    result = parse_ternary_red_source(source, "expressions-root-discriminator")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.to_s.should eq("Expressions")
    root.children.size.should eq(2)
    expect_ternary_red_node(tree, source, "true ? 1 : 2", ["true", "1", "2"])
    expect_ternary_red_node(tree, source, "flag ? 1 : 2", ["flag", "1", "2"])
  end

  it "rejects missing arms and keeps block If distinct" do
    {"flag ? true", "flag ? true :"}.each_with_index do |source, index|
      result = parse_ternary_red_source(source, "missing-arm-#{index}")
      result.status.should_not eq(AdamasV2::ParseStatus::Complete)
      result.tree.should be_nil
    end

    source = "class TernaryIfControl\n  def choose(flag : Bool) : Int32\n    if flag\n      1\n    else\n      2\n    end\n  end\nend\n"
    result = parse_ternary_red_source(source, "ordinary-if-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count { |node| node.kind.to_s == "If" }.should eq(1)
    ternary_red_nodes(tree).should be_empty
  end

  it "keeps inclusive and exclusive ranges in ternary conditions and nested arms" do
    source = "1..2 ? 3...4 : false ? 5..6 : 7...8"
    result = parse_ternary_red_source(source, "range-ternary-nesting")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    outer = expect_ternary_red_node(
      tree, source, source, ["1..2", "3...4", "false ? 5..6 : 7...8"]
    )
    condition = tree.resolve(outer.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
    condition.value.should eq("..")
    true_arm = tree.resolve(outer.children[1])
    true_arm.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)
    true_arm.value.should eq("...")

    nested = tree.resolve(outer.children[2])
    nested.kind.should eq(AdamasV2::SyntaxNodeKind::Ternary)
    nested.children.map { |ref| ternary_red_slice(source, tree.resolve(ref).span) }.should eq(
      ["false", "5..6", "7...8"]
    )
    nested.children[1..].map { |ref| tree.resolve(ref) }.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::RangeLiteral,
      AdamasV2::SyntaxNodeKind::RangeLiteral,
    ])
    tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::RangeLiteral }
      .sort_by(&.span.start_byte)
      .map { |node| {ternary_red_slice(source, node.span), node.value} }
      .should eq([{"1..2", ".."}, {"3...4", "..."}, {"5..6", ".."}, {"7...8", "..."}])
  end

  it "admits interpolated strings in ternary conditions and arms" do
    arm_source = "root.ends_with?(\"/\") ? root : \"#" + "{root}/\"\n"
    arm_result = parse_ternary_red_source(arm_source, "interpolated-false-arm")
    arm_result.status.should eq(AdamasV2::ParseStatus::Complete), arm_result.issue.try(&.message)
    arm_tree = arm_result.tree.not_nil!
    arm = expect_ternary_red_node(
      arm_tree, arm_source, arm_source.strip,
      ["root.ends_with?(\"/\")", "root", "\"" + "#" + "{root}/\""]
    )
    arm_tree.resolve(arm.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::InterpolatedString)

    condition_source = "\"#" + "{root}\" ? true : false\n"
    condition_result = parse_ternary_red_source(condition_source, "interpolated-condition")
    condition_result.status.should eq(AdamasV2::ParseStatus::Complete), condition_result.issue.try(&.message)
    condition_tree = condition_result.tree.not_nil!
    condition = expect_ternary_red_node(
      condition_tree, condition_source, condition_source.strip,
      ["\"" + "#" + "{root}\"", "true", "false"]
    )
    condition_tree.resolve(condition.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::InterpolatedString)
  end
end
