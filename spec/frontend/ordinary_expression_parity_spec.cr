require "../spec_helper"

private enum OrdinaryExpressionContext
  TopLevel
  FreeFunction
  NominalMethod
end

private def ordinary_expression_parity_source(context : OrdinaryExpressionContext, expression : String) : String
  statements = [
    "flag = true",
    "index = 1",
    "items = index",
    "left = 1",
    "right = 2",
    expression,
  ]

  case context
  when OrdinaryExpressionContext::TopLevel
    statements.join("\n") + "\n"
  when OrdinaryExpressionContext::FreeFunction
    "def probe() : Int32\n" + statements.map { |statement| "  #{statement}" }.join("\n") + "\nend\n"
  when OrdinaryExpressionContext::NominalMethod
    "class Probe\n  def run\n" + statements.map { |statement| "    #{statement}" }.join("\n") + "\n  end\nend\n"
  else
    raise "unknown ordinary-expression parser context"
  end
end

private def ordinary_expression_parity_parse(context : OrdinaryExpressionContext, expression : String) : AdamasV2::ParseResult
  source = ordinary_expression_parity_source(context, expression)
  unit = AdamasV2::SourceUnitKey.new("ordinary-expression-parity", "mem://ordinary-expression-parity", "root")
  AdamasV2::Parser.new(AdamasV2::SourceRevision.capture(unit, source.to_slice)).parse
end

private def ordinary_expression_parity_source_slice(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def ordinary_expression_parity_tree(result : AdamasV2::ParseResult) : AdamasV2::SyntaxTree
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.tree.not_nil!
end

private def ordinary_expression_parity_expression_node(
  result : AdamasV2::ParseResult,
  expression : String,
  kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  tree = ordinary_expression_parity_tree(result)
  source = String.new(result.revision.bytes)
  start = source.index(expression).not_nil!
  finish = start + expression.bytesize
  node = tree.nodes.find do |candidate|
    candidate.kind == kind && candidate.span.start_byte.to_i == start && candidate.span.end_byte.to_i == finish
  end
  node.should_not be_nil
  ordinary_expression_parity_source_slice(result, node.not_nil!.span).should eq(expression)
  node.not_nil!
end

private def ordinary_expression_parity_assert_comparison(context : OrdinaryExpressionContext) : Nil
  expression = "left < right == index"
  result = ordinary_expression_parity_parse(context, expression)
  tree = ordinary_expression_parity_tree(result)
  outer = ordinary_expression_parity_expression_node(result, expression, AdamasV2::SyntaxNodeKind::Call)
  outer.name.should eq("<")
  outer.call_form.should eq(AdamasV2::CallForm::Operator)
  outer_name_span = outer.name_span
  outer_name_span.should_not be_nil
  ordinary_expression_parity_source_slice(result, outer_name_span.not_nil!).should eq("<")

  left = tree.resolve(outer.children.first)
  left.kind.var?.should be_true
  left.name.should eq("left")

  inner = tree.resolve(outer.children.last)
  inner.kind.call?.should be_true
  inner.name.should eq("==")
  inner.call_form.should eq(AdamasV2::CallForm::Operator)
  ordinary_expression_parity_source_slice(result, inner.span).should eq("right == index")
  inner_name_span = inner.name_span
  inner_name_span.should_not be_nil
  ordinary_expression_parity_source_slice(result, inner_name_span.not_nil!).should eq("==")
  tree.resolve(inner.children.first).name.should eq("right")
  tree.resolve(inner.children.last).name.should eq("index")
end

private def ordinary_expression_parity_assert_index_arithmetic(context : OrdinaryExpressionContext) : Nil
  expression = "items[index + 1]"
  result = ordinary_expression_parity_parse(context, expression)
  tree = ordinary_expression_parity_tree(result)
  index_read = ordinary_expression_parity_expression_node(result, expression, AdamasV2::SyntaxNodeKind::Call)
  index_read.call_form.should eq(AdamasV2::CallForm::IndexRead)
  index_read.children.size.should eq(2)
  receiver = tree.resolve(index_read.children.first)
  receiver.kind.var?.should be_true
  receiver.name.should eq("items")

  arithmetic = tree.resolve(index_read.children.last)
  arithmetic.kind.call?.should be_true
  arithmetic.name.should eq("+")
  arithmetic.call_form.should eq(AdamasV2::CallForm::Operator)
  ordinary_expression_parity_source_slice(result, arithmetic.span).should eq("index + 1")
  ordinary_expression_parity_source_slice(result, arithmetic.name_span.not_nil!).should eq("+")
  tree.resolve(arithmetic.children.first).name.should eq("index")
  tree.resolve(arithmetic.children.last).value.should eq("1")
end

private def ordinary_expression_parity_assert_symbol_ternary(context : OrdinaryExpressionContext) : Nil
  expression = "flag ? :ready : :missing"
  result = ordinary_expression_parity_parse(context, expression)
  tree = ordinary_expression_parity_tree(result)
  ternary = ordinary_expression_parity_expression_node(result, expression, AdamasV2::SyntaxNodeKind::Ternary)
  ternary.children.size.should eq(3)
  condition = tree.resolve(ternary.children[0])
  condition.kind.var?.should be_true
  condition.name.should eq("flag")

  ready = tree.resolve(ternary.children[1])
  ready.kind.to_s.should eq("SymbolLiteral")
  ready.value.should eq("ready")
  ordinary_expression_parity_source_slice(result, ready.span).should eq(":ready")

  missing = tree.resolve(ternary.children[2])
  missing.kind.to_s.should eq("SymbolLiteral")
  missing.value.should eq("missing")
  ordinary_expression_parity_source_slice(result, missing.span).should eq(":missing")
end

private def ordinary_expression_parity_assert_namespaced_receiver_call(context : OrdinaryExpressionContext) : Nil
  expression = "Namespace::Receiver.fetch(items[index + 1])"
  result = ordinary_expression_parity_parse(context, expression)
  tree = ordinary_expression_parity_tree(result)
  call = ordinary_expression_parity_expression_node(result, expression, AdamasV2::SyntaxNodeKind::Call)
  call.name.should eq("fetch")
  call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
  ordinary_expression_parity_source_slice(result, call.name_span.not_nil!).should eq("fetch")
  call.children.size.should eq(2)

  receiver = tree.resolve(call.children[0])
  receiver.kind.path?.should be_true
  receiver.children.map { |ref| tree.resolve(ref).name }.should eq(["Namespace", "Receiver"])
  ordinary_expression_parity_source_slice(result, receiver.span).should eq("Namespace::Receiver")

  index_read = tree.resolve(call.children[1])
  index_read.call_form.should eq(AdamasV2::CallForm::IndexRead)
  ordinary_expression_parity_source_slice(result, index_read.span).should eq("items[index + 1]")
  tree.resolve(index_read.children[0]).name.should eq("items")
  arithmetic = tree.resolve(index_read.children[1])
  arithmetic.name.should eq("+")
  arithmetic.call_form.should eq(AdamasV2::CallForm::Operator)
  ordinary_expression_parity_source_slice(result, arithmetic.name_span.not_nil!).should eq("+")
  tree.resolve(arithmetic.children[0]).name.should eq("index")
  tree.resolve(arithmetic.children[1]).value.should eq("1")
end

private def ordinary_expression_parity_assert_named_argument(context : OrdinaryExpressionContext) : Nil
  expression = "decode(key: index + 1)"
  result = ordinary_expression_parity_parse(context, expression)
  tree = ordinary_expression_parity_tree(result)
  call = ordinary_expression_parity_expression_node(result, expression, AdamasV2::SyntaxNodeKind::Call)
  call.name.should eq("decode")
  call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
  call.children.size.should eq(1)

  named = tree.resolve(call.children.first)
  named.kind.to_s.should eq("NamedArgument")
  named.name.should eq("key")
  ordinary_expression_parity_source_slice(result, named.name_span.not_nil!).should eq("key")
  arithmetic = tree.resolve(named.children.first)
  arithmetic.name.should eq("+")
  arithmetic.call_form.should eq(AdamasV2::CallForm::Operator)
  ordinary_expression_parity_source_slice(result, arithmetic.name_span.not_nil!).should eq("+")
  tree.resolve(arithmetic.children.first).name.should eq("index")
  tree.resolve(arithmetic.children.last).value.should eq("1")
end

describe "ordinary expression grammar across parser contexts" do
  it "parses the same comparison precedence and operator spans at top level" do
    ordinary_expression_parity_assert_comparison(OrdinaryExpressionContext::TopLevel)
  end

  it "parses the same comparison precedence and operator spans in a free function" do
    ordinary_expression_parity_assert_comparison(OrdinaryExpressionContext::FreeFunction)
  end

  it "parses the same comparison precedence and operator spans in a nominal method" do
    ordinary_expression_parity_assert_comparison(OrdinaryExpressionContext::NominalMethod)
  end

  it "parses index arithmetic at top level" do
    ordinary_expression_parity_assert_index_arithmetic(OrdinaryExpressionContext::TopLevel)
  end

  it "parses index arithmetic in a free function" do
    ordinary_expression_parity_assert_index_arithmetic(OrdinaryExpressionContext::FreeFunction)
  end

  it "parses index arithmetic in a nominal method" do
    ordinary_expression_parity_assert_index_arithmetic(OrdinaryExpressionContext::NominalMethod)
  end

  it "parses symbol ternaries at top level" do
    ordinary_expression_parity_assert_symbol_ternary(OrdinaryExpressionContext::TopLevel)
  end

  it "parses symbol ternaries in a free function" do
    ordinary_expression_parity_assert_symbol_ternary(OrdinaryExpressionContext::FreeFunction)
  end

  it "parses symbol ternaries in a nominal method" do
    ordinary_expression_parity_assert_symbol_ternary(OrdinaryExpressionContext::NominalMethod)
  end

  it "parses namespaced receiver calls with arithmetic arguments at top level" do
    ordinary_expression_parity_assert_namespaced_receiver_call(OrdinaryExpressionContext::TopLevel)
  end

  it "parses namespaced receiver calls with arithmetic arguments in a free function" do
    ordinary_expression_parity_assert_namespaced_receiver_call(OrdinaryExpressionContext::FreeFunction)
  end

  it "parses namespaced receiver calls with arithmetic arguments in a nominal method" do
    ordinary_expression_parity_assert_namespaced_receiver_call(OrdinaryExpressionContext::NominalMethod)
  end

  it "keeps named direct-call arguments and their expression values in nominal methods" do
    ordinary_expression_parity_assert_named_argument(OrdinaryExpressionContext::NominalMethod)
  end
end
