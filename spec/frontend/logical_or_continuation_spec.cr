require "../spec_helper"

private def logical_or_continuation_result(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("logical-or-continuation-spec", "mem://logical-or-continuation", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def logical_or_continuation_method(expression : String) : String
  "class Probe\n  def value\n    #{expression}\n  end\nend\n"
end

private def logical_or_continuation_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def logical_or_rebound_tree(tree : AdamasV2::SyntaxTree, source : String) : AdamasV2::SyntaxTree
  source.bytesize.should eq(tree.revision.byte_size)
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "logical-or-rebound")
  original_nodes = tree.nodes
  refs = original_nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  rehome_span = ->(span : AdamasV2::SourceSpan) {
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  }
  nodes = original_nodes.map do |node|
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, rehome_span.call(parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32], node.kind, rehome_span.call(node.span), node.name, node.value,
      node.children.map { |child| refs[child.index.to_i32] }, node.call_form,
      node.name_span.try { |span| rehome_span.call(span) }, node.path_is_absolute,
      node.is_struct, node.is_abstract, node.visibility,
      node.end_span.try { |span| rehome_span.call(span) }, node.integer_literal, parameters,
      node.header_span.try { |span| rehome_span.call(span) }
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def logical_or_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::Or }
end

describe "logical OR line continuation" do
  it "continues after OR through existing method-body, if, and while expression routes" do
    method_source = logical_or_continuation_method("true ||\n      false")
    method_result = logical_or_continuation_result(method_source)
    method_result.status.should eq(AdamasV2::ParseStatus::Complete), method_result.issue.try(&.message)
    method_tree = method_result.tree.not_nil!
    logical_or_nodes(method_tree).size.should eq(1)
    logical_or_continuation_text(method_tree, logical_or_nodes(method_tree).first.span).should eq("true ||\n      false")

    control_source = "class Probe\n  def value\n    if true ||\n        false\n      true\n    else\n      false\n    end\n    while true ||\n           false\n      true\n    end\n  end\nend\n"
    control_result = logical_or_continuation_result(control_source)
    control_result.status.should eq(AdamasV2::ParseStatus::Complete), control_result.issue.try(&.message)
    control_tree = control_result.tree.not_nil!
    condition_nodes = control_tree.nodes.select do |node|
      node.kind == AdamasV2::SyntaxNodeKind::If || node.kind == AdamasV2::SyntaxNodeKind::While
    end
    condition_nodes.size.should eq(2)
    condition_nodes.each do |node|
      condition = control_tree.resolve(node.children.first)
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    end
  end

  it "preserves horizontal, comment, blank-line, and CRLF continuation trivia and full spans" do
    {
      {"horizontal", "true ||    false"},
      {"comment", "true || # comment\n  false"},
      {"blank-lines", "true ||\n\n  false"},
      {"crlf", "true || # comment\r\n  false"},
    }.each do |label, expression|
      source = logical_or_continuation_method(expression)
      result = logical_or_continuation_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      nodes = logical_or_nodes(tree)
      nodes.size.should eq(1), label
      node = nodes.first
      node.children.size.should eq(2), label
      logical_or_continuation_text(tree, node.span).should eq(expression), label
      left = tree.resolve(node.children[0])
      right = tree.resolve(node.children[1])
      logical_or_continuation_text(tree, left.span).should eq("true"), label
      logical_or_continuation_text(tree, right.span).should eq("false"), label
    end
  end

  it "keeps AND precedence, repeated OR left association, operand order, and span" do
    expression = "true ||\n false && true ||\n false"
    source = logical_or_continuation_method(expression)
    result = logical_or_continuation_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    nodes = logical_or_nodes(tree)
    nodes.size.should eq(2)

    outer = nodes.find { |node| logical_or_continuation_text(tree, node.span) == expression }.not_nil!
    outer.children.size.should eq(2)
    left_or = tree.resolve(outer.children[0])
    left_or.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    right = tree.resolve(outer.children[1])
    logical_or_continuation_text(tree, right.span).should eq("false")
    and_node = tree.resolve(left_or.children[1])
    and_node.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    logical_or_continuation_text(tree, outer.span).should eq(expression)
  end

  it "rejects missing operands at end, EOF, and semicolon with ExpectedExpression" do
    {
      {"end", "class Probe\n  def value\n    true ||\n  end\nend\n"},
      {"eof", "class Probe\n  def value\n    true ||\n"},
      {"semicolon", "class Probe\n  def value\n    true ||\n    ; false\n  end\nend\n"},
    }.each do |label, source|
      result = logical_or_continuation_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil, label
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression), label
      issue.range.as(AdamasV2::SourceSpan).validate_for!(result.revision)
    end
  end

  it "rejects a second logical operator in the right-operand slot at that token" do
    {
      {"or", "||"},
      {"and", "&&"},
    }.each do |label, second_operator|
      expression = "true ||\n #{second_operator} false"
      source = logical_or_continuation_method(expression)
      result = logical_or_continuation_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil, label
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression), label
      operator_start = source.index(second_operator).not_nil!
      operator_start = source.index(second_operator, operator_start + second_operator.bytesize).not_nil! if second_operator == "||"
      range = issue.range.as(AdamasV2::SourceSpan)
      range.start_byte.should eq(operator_start.to_i64), label
      range.end_byte.should eq((operator_start + second_operator.bytesize).to_i64), label
    end
  end

  it "keeps a newline before OR at the existing unsupported statement boundary" do
    before_operator = logical_or_continuation_result(logical_or_continuation_method("true\n|| false"))
    before_operator.status.should eq(AdamasV2::ParseStatus::Unsupported), before_operator.issue.try(&.message)
    before_operator.tree.should be_nil
    before_operator.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  end

  it "rejects a source-backed Or tree whose newline is before the operator" do
    same_line_source = logical_or_continuation_method("true || false")
    same_line_result = logical_or_continuation_result(same_line_source)
    same_line_result.status.should eq(AdamasV2::ParseStatus::Complete), same_line_result.issue.try(&.message)
    operator_start = same_line_source.index("||").not_nil!
    forged_bytes = same_line_source.to_slice.dup
    forged_bytes[operator_start - 1] = '\n'.ord.to_u8
    forged_source = String.new(forged_bytes)
    forged_source.bytesize.should eq(same_line_source.bytesize)
    error = expect_raises(ArgumentError) do
      logical_or_rebound_tree(same_line_result.tree.not_nil!, forged_source)
    end
    error.message.should eq("Or requires two source-ordered operands and an exact || operator")
  end

  it "keeps ordinary method-body statement newlines separate" do
    source = "class Probe\n  def value\n    true\n    false\n  end\nend\n"
    result = logical_or_continuation_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    logical_or_nodes(tree).should be_empty
    method_body = tree.nodes.find(&.kind.method_body?).not_nil!
    body = tree.resolve(method_body.children.first)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    body.children.size.should eq(2)
  end

  it "admits a top-level OR expression across a line continuation" do
    result = logical_or_continuation_result("true ||\n false")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    root.children.size.should eq(2)
    left = tree.resolve(root.children[0])
    left.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    left.value.should eq("true")
    right = tree.resolve(root.children[1])
    right.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    right.value.should eq("false")
    root.span.start_byte.should eq(0)
    root.span.end_byte.should eq("true ||\n false".bytesize)
    String.new(result.revision.bytes[root.span.start_byte.to_i...root.span.end_byte.to_i]).should eq("true ||\n false")
  end
end
