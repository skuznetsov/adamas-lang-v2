require "../spec_helper"

private def binary_operator_tier_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("binary-operator-tier-spec", "mem://binary-operator-tier-spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def binary_operator_tier_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def binary_operator_tier_function_expression(result : AdamasV2::ParseResult) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  function = tree.nodes.find(&.kind.function_def?).not_nil!
  body = tree.resolve(function.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionBody)
  body.children.size.should eq(1)
  tree.resolve(body.children.first)
end

private def binary_operator_tier_method_expression(result : AdamasV2::ParseResult) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  method = tree.nodes.find(&.kind.method_def?).not_nil!
  body = tree.resolve(method.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  body.children.size.should eq(1)
  tree.resolve(body.children.first)
end

describe "shared binary operator tiers" do
  it "preserves scalar relational-over-equality precedence at the root and in a free function" do
    top_source = "1 < 2 == 3"
    top = binary_operator_tier_parse(top_source)
    top.status.should eq(AdamasV2::ParseStatus::Complete), top.issue.try(&.message)
    top_tree = top.tree.not_nil!
    top_outer = top_tree.resolve(top.root.not_nil!)
    top_outer.name.should eq("<")
    top_outer.call_form.should eq(AdamasV2::CallForm::Operator)
    binary_operator_tier_text(top, top_outer.name_span.not_nil!).should eq("<")
    binary_operator_tier_text(top, top_outer.span).should eq(top_source)
    top_inner = top_tree.resolve(top_outer.children.last)
    top_inner.name.should eq("==")
    binary_operator_tier_text(top, top_inner.name_span.not_nil!).should eq("==")
    top_tree.resolve(top_inner.children.first).value.should eq("2")
    top_tree.resolve(top_inner.children.last).value.should eq("3")

    function_source = "def compare() : Int32\n  1 < 2 == 3\nend\n"
    function = binary_operator_tier_parse(function_source)
    function.status.should eq(AdamasV2::ParseStatus::Complete), function.issue.try(&.message)
    function_tree = function.tree.not_nil!
    function_outer = binary_operator_tier_function_expression(function)
    function_outer.name.should eq("<")
    binary_operator_tier_text(function, function_outer.name_span.not_nil!).should eq("<")
    binary_operator_tier_text(function, function_outer.span).should eq("1 < 2 == 3")
    function_inner = function_tree.resolve(function_outer.children.last)
    function_inner.name.should eq("==")
    binary_operator_tier_text(function, function_inner.name_span.not_nil!).should eq("==")
  end

  it "preserves nominal relational-over-equality precedence and operator name spans" do
    source = "class Compare\n  def value\n    1 < 2 == 3\n  end\nend\n"
    result = binary_operator_tier_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = binary_operator_tier_method_expression(result)
    outer.name.should eq("<")
    outer.call_form.should eq(AdamasV2::CallForm::Operator)
    binary_operator_tier_text(result, outer.name_span.not_nil!).should eq("<")
    binary_operator_tier_text(result, outer.span).should eq("1 < 2 == 3")
    inner = tree.resolve(outer.children.last)
    inner.name.should eq("==")
    binary_operator_tier_text(result, inner.name_span.not_nil!).should eq("==")
    tree.resolve(inner.children.first).value.should eq("2")
    tree.resolve(inner.children.last).value.should eq("3")
  end

  it "keeps both tiers left-associative and preserves explicit grouping" do
    scalar = binary_operator_tier_parse("1 == 2 == 3")
    scalar.status.should eq(AdamasV2::ParseStatus::Complete), scalar.issue.try(&.message)
    scalar_tree = scalar.tree.not_nil!
    scalar_outer = scalar_tree.resolve(scalar.root.not_nil!)
    scalar_outer.name.should eq("==")
    scalar_inner = scalar_tree.resolve(scalar_outer.children.first)
    scalar_inner.name.should eq("==")
    scalar_tree.resolve(scalar_inner.children.first).value.should eq("1")
    scalar_tree.resolve(scalar_inner.children.last).value.should eq("2")
    scalar_tree.resolve(scalar_outer.children.last).value.should eq("3")

    nominal_source = "class Compare\n  def value\n    1 < 2 < 3\n  end\nend\n"
    nominal = binary_operator_tier_parse(nominal_source)
    nominal.status.should eq(AdamasV2::ParseStatus::Complete), nominal.issue.try(&.message)
    nominal_tree = nominal.tree.not_nil!
    nominal_outer = binary_operator_tier_method_expression(nominal)
    nominal_outer.name.should eq("<")
    nominal_inner = nominal_tree.resolve(nominal_outer.children.first)
    nominal_inner.name.should eq("<")
    nominal_tree.resolve(nominal_inner.children.first).value.should eq("1")
    nominal_tree.resolve(nominal_inner.children.last).value.should eq("2")
    nominal_tree.resolve(nominal_outer.children.last).value.should eq("3")

    grouped_source = "class Compare\n  def value\n    (1 < 2) == 3\n  end\nend\n"
    grouped = binary_operator_tier_parse(grouped_source)
    grouped.status.should eq(AdamasV2::ParseStatus::Complete), grouped.issue.try(&.message)
    grouped_tree = grouped.tree.not_nil!
    grouped_outer = binary_operator_tier_method_expression(grouped)
    grouped_outer.name.should eq("==")
    left_group = grouped_tree.resolve(grouped_outer.children.first)
    left_group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped_tree.resolve(left_group.children.first).name.should eq("<")
  end

  it "uses the shared malformed-operand classifications in scalar and nominal contexts" do
    scalar_newline = binary_operator_tier_parse("1 <\n 2")
    scalar_newline.status.should eq(AdamasV2::ParseStatus::Unsupported)

    nominal_newline = binary_operator_tier_parse("class Compare\n  def value\n    1 <\n      2\n  end\nend\n")
    nominal_newline.status.should eq(AdamasV2::ParseStatus::Unsupported)
    nominal_newline.issue.not_nil!.message.should eq("line continuation after < is outside the SourceSpan slice")
    scalar_newline.issue.not_nil!.message.should eq(nominal_newline.issue.not_nil!.message)

    scalar_repeated = binary_operator_tier_parse("1 < == 2")
    scalar_repeated.status.should eq(AdamasV2::ParseStatus::Rejected)
    scalar_repeated.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)

    nominal_repeated = binary_operator_tier_parse("class Compare\n  def value\n    1 < == 2\n  end\nend\n")
    nominal_repeated.status.should eq(AdamasV2::ParseStatus::Rejected)
    nominal_repeated.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    scalar_repeated.issue.not_nil!.message.should eq(nominal_repeated.issue.not_nil!.message)

    scalar_eof = binary_operator_tier_parse("1 <")
    scalar_eof.status.should eq(AdamasV2::ParseStatus::Rejected)
    scalar_eof.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    scalar_eof.issue.not_nil!.message.should eq("expected an expression after <")

    nominal_eof = binary_operator_tier_parse("class Compare\n  def value\n    1 <")
    nominal_eof.status.should eq(AdamasV2::ParseStatus::Rejected)
    nominal_eof.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    nominal_eof.issue.not_nil!.message.should eq("expected an expression after <")
  end
end
