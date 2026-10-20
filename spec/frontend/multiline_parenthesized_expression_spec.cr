require "../spec_helper"

private def multiline_parenthesized_expression_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multiline-parenthesized-expression", "mem://multiline-parenthesized-expression/probe", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

describe "multiline parenthesized common expressions" do
  it "preserves a parenthesized multiline if expression and its exact source span" do
    source = "(\n if flag\n 1\n else\n 2\n end\n)\n"
    result = multiline_parenthesized_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    group = tree.nodes.find(&.kind.expressions_paren?).not_nil!
    group.span.start_byte.should eq(0)
    group.span.end_byte.should eq(source.index(")\n").not_nil!.to_i64 + 1)
    source.byte_slice(group.span.start_byte.to_i32, (group.span.end_byte - group.span.start_byte).to_i32).should eq("(\n if flag\n 1\n else\n 2\n end\n)")
    child = tree.resolve(group.children.first)
    child.kind.to_s.should eq("If")
    source.byte_slice(child.span.start_byte.to_i32, (child.span.end_byte - child.span.start_byte).to_i32).should eq("if flag\n 1\n else\n 2\n end")
  end

  it "accepts complete comment trivia and LF or CRLF at both group edges" do
    [
      "(\n  # leading comment\n  1 # trailing comment\n)\n",
      "(\r\n  # leading comment\r\n  1 # trailing comment\r\n)\r\n",
    ].each_with_index do |source, index|
      result = multiline_parenthesized_expression_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "case #{index}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      group = tree.nodes.find(&.kind.expressions_paren?).not_nil!
      source.byte_slice(group.span.start_byte.to_i32, (group.span.end_byte - group.span.start_byte).to_i32).should eq(source[0...source.index(')').not_nil! + 1])
      tree.resolve(group.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    end
  end

  it "composes through a method assignment and nested group around a control expression" do
    source = "def value(flag : Bool) : Int32\n  result = (\n    if flag\n      (1)\n    else\n      2\n    end\n  )\n  result\nend\n"
    result = multiline_parenthesized_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.expressions_paren?).should eq(2)
    tree.nodes.count(&.kind.if?).should eq(1)
  end

  it "keeps empty, multi-statement, and extra-token groups outside this slice" do
    [
      {"()", AdamasV2::ParseStatus::Rejected},
      {"(\n 1;\n 2\n)", AdamasV2::ParseStatus::Unsupported},
      {"(\n 1\n 2\n)", AdamasV2::ParseStatus::Unsupported},
    ].each_with_index do |(source, expected_status), index|
      result = multiline_parenthesized_expression_parse(source)
      result.status.should eq(expected_status), "case #{index}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "rejects a source-matching NumberLiteral forged inside a leading or trailing comment" do
    [
      "(\n # 1\n 1\n)\n",
      "(\n 1 # 1\n)\n",
    ].each_with_index do |source, index|
      result = multiline_parenthesized_expression_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "case #{index}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      number = tree.nodes.find(&.kind.number_literal?).not_nil!
      comment_digit = source.index("# 1").not_nil!.to_i64 + 2
      forged = AdamasV2::SyntaxNode.new(
        number.ref, number.kind,
        AdamasV2::SourceSpan.new(tree.revision, comment_digit, comment_digit + 1),
        number.name, number.value, number.children, number.call_form, number.name_span,
        number.path_is_absolute, number.is_struct, number.is_abstract, number.visibility,
        number.end_span, number.integer_literal, number.block_parameters, number.header_span
      )
      nodes = tree.nodes.map { |node| node.ref == number.ref ? forged : node }

      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
      end
    end
  end

  it "does not treat a right parenthesis inside a comment as the group closer" do
    result = multiline_parenthesized_expression_parse("(\n 1 # )\n")

    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.issue.should_not be_nil
  end

  it "rejects a forged group span shifted past the source closing delimiter" do
    source = "(\n if flag\n 1\n else\n 2\n end\n)\n"
    tree = multiline_parenthesized_expression_parse(source).tree.not_nil!
    group = tree.nodes.find(&.kind.expressions_paren?).not_nil!
    shifted = AdamasV2::SyntaxNode.new(
      group.ref, group.kind,
      AdamasV2::SourceSpan.new(tree.revision, group.span.start_byte, group.span.end_byte + 1),
      group.name, group.value, group.children, group.call_form, group.name_span,
      group.path_is_absolute, group.is_struct, group.is_abstract, group.visibility,
      group.end_span, group.integer_literal
    )
    nodes = tree.nodes.map { |node| node.ref == group.ref ? shifted : node }

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
    end
  end
end
