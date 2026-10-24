require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def signed_float_expression_parse(expression : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  source = "class SignedFloatProbe\n  def value\n    #{expression}\n  end\nend\n"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("signed-float-expression", "mem://signed-float/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def signed_float_transfer_parse(expression : String, keyword : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  body = if keyword == "return"
           "#{expression}"
         else
           "while true\n      #{expression}\n    end"
         end
  source = "class SignedFloatTransferProbe\n  def value\n    #{body}\n  end\nend\n"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("signed-float-transfer", "mem://signed-float-transfer/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def signed_float_operator(tree : AdamasV2::SyntaxTree, operator : String) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call? && node.name == operator && node.call_form == AdamasV2::CallForm::Operator && node.children.size == 2
  end.not_nil!
end

private def signed_float_source(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def reject_forged_float_node(
  source : String,
  start_byte : Int64,
  end_byte : Int64,
  value : String?,
  float_literal : AdamasV2::FloatLiteralPayload?,
  integer_literal : AdamasV2::IntegerLiteralPayload? = nil,
  kind : AdamasV2::SyntaxNodeKind = AdamasV2::SyntaxNodeKind::NumberLiteral,
) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("forged-float-node", "mem://forged-float/#{source}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-float-tree")
  ref = AdamasV2::NodeRef.new(arena, 0_i64)
  span = AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
  node = AdamasV2::SyntaxNode.new(
    ref,
    kind,
    span,
    nil,
    value,
    [] of AdamasV2::NodeRef,
    integer_literal: integer_literal,
    float_literal: float_literal
  )

  expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(revision, arena, ref, [node])
  end
end

describe "signed float expression composition" do
  it "matches Pin's arithmetic AST for signed right-hand float tokens" do
    {
      {"1.5+2.5", "+", "1.5", "2.5", true},
      {"1.5-2.5", "-", "1.5", "2.5", true},
      {"1+2.5", "+", "1", "2.5", false},
    }.each_with_index do |(expression, operator, left_spelling, right_spelling, left_is_float), index|
      revision, parsed = signed_float_expression_parse(expression, "arithmetic-#{index}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{expression}: #{parsed.status}: #{parsed.issue.try(&.message)}"
      tree = parsed.tree.not_nil!
      binary = signed_float_operator(tree, operator)
      binary.children.size.should eq(2)
      left = tree.resolve(binary.children[0])
      right = tree.resolve(binary.children[1])
      signed_float_source(revision, binary.span).should eq(expression)
      signed_float_source(revision, binary.name_span.not_nil!).should eq(operator)
      signed_float_source(revision, left.span).should eq(left_spelling)
      signed_float_source(revision, right.span).should eq(right_spelling)
      if left_is_float
        left.float_literal.not_nil!.raw_spelling.should eq(left_spelling)
      else
        left.integer_literal.not_nil!.raw_spelling.should eq(left_spelling)
      end
      right.integer_literal.should be_nil
      right.float_literal.not_nil!.raw_spelling.should eq(right_spelling)
    end
  end

  it "keeps signed arithmetic inside one command-call argument across spacing forms" do
    {
      "consume 1.5+2.5",
      "consume 1.5 + 2.5",
      "consume 1.5 +2.5",
      "consume 1.5+ 2.5",
      "consume 1 + 2.5",
    }.each_with_index do |expression, index|
      _revision, parsed = signed_float_expression_parse(expression, "command-#{index}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{expression}: #{parsed.status}: #{parsed.issue.try(&.message)}"
      tree = parsed.tree.not_nil!
      command = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
      command.children.size.should eq(1), expression
      binary = tree.resolve(command.children.first)
      binary.kind.call?.should be_true, expression
      binary.name.should eq("+"), expression
      binary.call_form.should eq(AdamasV2::CallForm::Operator), expression
      binary.children.size.should eq(2), expression
      tree.resolve(binary.children[1]).float_literal.not_nil!.raw_spelling.should eq("2.5"), expression
    end

    {"consume +1.5", "consume -1.5"}.each_with_index do |expression, index|
      _revision, parsed = signed_float_expression_parse(expression, "command-atom-#{index}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      command = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
      command.children.size.should eq(1)
      argument = tree.resolve(command.children.first)
      expected_spelling = index == 0 ? "+1.5" : "-1.5"
      argument.float_literal.not_nil!.raw_spelling.should eq(expected_spelling)
    end
  end

  it "distinguishes compact outer arithmetic from a spaced transfer payload" do
    {"return", "break", "next"}.each do |keyword|
      compact, compact_result = signed_float_transfer_parse("#{keyword}+1.5", keyword, "#{keyword}-compact")
      compact_result.status.should eq(AdamasV2::ParseStatus::Complete), compact_result.issue.try(&.message)
      compact_tree = compact_result.tree.not_nil!
      binary = signed_float_operator(compact_tree, "+")
      transfer = compact_tree.resolve(binary.children[0])
      transfer.kind.control_transfer?.should be_true
      transfer.kind.to_s.downcase.should eq(keyword)
      transfer.children.should be_empty
      signed_float_source(compact, binary.name_span.not_nil!).should eq("+")
      signed_float_source(compact, compact_tree.resolve(binary.children[1]).span).should eq("1.5")

      spaced, spaced_result = signed_float_transfer_parse("#{keyword} +1.5", keyword, "#{keyword}-spaced")
      spaced_result.status.should eq(AdamasV2::ParseStatus::Complete), spaced_result.issue.try(&.message)
      spaced_tree = spaced_result.tree.not_nil!
      spaced_transfer = spaced_tree.nodes.find(&.kind.control_transfer?).not_nil!
      spaced_transfer.kind.to_s.downcase.should eq(keyword)
      spaced_transfer.children.size.should eq(1)
      payload = spaced_tree.resolve(spaced_transfer.children.first)
      payload.float_literal.not_nil!.raw_spelling.should eq("+1.5")
      spaced_tree.nodes.any? { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == "+" }.should be_false

      _full_space, full_space_result = signed_float_transfer_parse("#{keyword} + 1.5", keyword, "#{keyword}-full-space")
      full_space_result.status.should_not eq(AdamasV2::ParseStatus::Complete), keyword
      full_space_result.tree.should be_nil
    end
  end

  it "preserves float payloads when a reachable syntax tree is copied" do
    _revision, parsed = signed_float_expression_parse("1.5", "copy-payload")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    original = parsed.tree.not_nil!
    original_float = original.nodes.find(&.kind.number_literal?).not_nil!
    copied = SyntaxTreeMutationHelpers.rebase_reachable(original, "float-copy-payload") { |node| node }
    copied_float = copied.nodes.find(&.kind.number_literal?).not_nil!
    copied_float.float_literal.should eq(original_float.float_literal)
    copied_float.value.should eq(original_float.value)
  end

  it "rejects forged float payload spelling, span, kind, and normalized value" do
    reject_forged_float_node("1.5", 0_i64, 3_i64, "1.5", AdamasV2::FloatLiteralPayload.new("1.6", AdamasV2::FloatLiteralKind::Float64))
    reject_forged_float_node("x1.5", 1_i64, 3_i64, "1.5", AdamasV2::FloatLiteralPayload.new("1.5", AdamasV2::FloatLiteralKind::Float64))
    reject_forged_float_node("1.5", 0_i64, 3_i64, "1.5", AdamasV2::FloatLiteralPayload.new("1.5", AdamasV2::FloatLiteralKind::Float32))
    reject_forged_float_node("1.5", 0_i64, 3_i64, "1.6", AdamasV2::FloatLiteralPayload.new("1.5", AdamasV2::FloatLiteralKind::Float64))
  end

  it "rejects conflicting integer-and-float and non-number float metadata" do
    reject_forged_float_node(
      "1.5",
      0_i64,
      3_i64,
      "1.5",
      AdamasV2::FloatLiteralPayload.new("1.5", AdamasV2::FloatLiteralKind::Float64),
      AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    )
    reject_forged_float_node(
      "true",
      0_i64,
      4_i64,
      "true",
      AdamasV2::FloatLiteralPayload.new("1.5", AdamasV2::FloatLiteralKind::Float64),
      kind: AdamasV2::SyntaxNodeKind::BoolLiteral
    )
  end
end
