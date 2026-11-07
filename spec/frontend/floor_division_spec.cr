require "../spec_helper"

private def floor_division_parse(lines : Array(String)) : AdamasV2::ParseResult
  body = lines.map { |line| "    #{line}\n" }.join
  source = "class FloorDivisionProbe\n  def value\n#{body}  end\nend\n"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("floor-division-spec", "mem://floor-division/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def floor_division_method_expression(result : AdamasV2::ParseResult) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  method = tree.nodes.find(&.kind.method_def?).not_nil!
  body = tree.resolve(method.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  body.children.size.should eq(1)
  statement = tree.resolve(body.children.first)
  if statement.kind.expressions?
    statement.children.size.should be > 0
    tree.resolve(statement.children.last)
  else
    statement
  end
end

private def floor_division_resolve(
  result : AdamasV2::ParseResult,
  node : AdamasV2::SyntaxNode,
  child_index : Int32,
) : AdamasV2::SyntaxNode
  result.tree.not_nil!.resolve(node.children[child_index])
end

private def floor_division_source_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def floor_division_expect_binary!(
  result : AdamasV2::ParseResult,
  operator : String = "//",
) : AdamasV2::SyntaxNode
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.tree.should_not be_nil
  node = floor_division_method_expression(result)
  node.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  node.call_form.should eq(AdamasV2::CallForm::Operator)
  node.name.should eq(operator)
  node.children.size.should eq(2)
  name_span = node.name_span.not_nil!
  floor_division_source_text(result, name_span).should eq(operator)
  node
end

describe "bounded integer floor-division syntax" do
  it "continues after completed locals with adjacent and spaced operators" do
    ["left//right", "left // right", "left\t//\tright"].each do |expression|
      result = floor_division_parse(["left = 8", "right = 2", expression])
      operator = floor_division_expect_binary!(result)
      floor_division_resolve(result, operator, 0).name.should eq("left")
      floor_division_resolve(result, operator, 1).name.should eq("right")
    end
  end

  it "continues after implicit method calls and qualified paths" do
    implicit = floor_division_parse(["numerator // denominator"])
    operator = floor_division_expect_binary!(implicit)
    left = floor_division_resolve(implicit, operator, 0)
    right = floor_division_resolve(implicit, operator, 1)
    left.call_form.should eq(AdamasV2::CallForm::Implicit)
    left.name.should eq("numerator")
    right.call_form.should eq(AdamasV2::CallForm::Implicit)
    right.name.should eq("denominator")

    qualified = floor_division_parse(["Math::Amount // denominator"])
    qualified_operator = floor_division_expect_binary!(qualified)
    path = floor_division_resolve(qualified, qualified_operator, 0)
    path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    path.children.size.should eq(2)
  end

  it "continues after grouped, direct-call, receiver-call, and index-read left operands" do
    grouped = floor_division_parse(["(numerator + offset) // denominator"])
    grouped_operator = floor_division_expect_binary!(grouped)
    floor_division_resolve(grouped, grouped_operator, 0).kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)

    direct_call = floor_division_parse(["read_amount() // divisor"])
    direct_operator = floor_division_expect_binary!(direct_call)
    floor_division_resolve(direct_call, direct_operator, 0).call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)

    receiver_call = floor_division_parse(["account.amount() // divisor"])
    receiver_operator = floor_division_expect_binary!(receiver_call)
    floor_division_resolve(receiver_call, receiver_operator, 0).call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)

    receiver_without_parens = floor_division_parse(["account.amount // divisor"])
    bare_receiver_operator = floor_division_expect_binary!(receiver_without_parens)
    floor_division_resolve(receiver_without_parens, bare_receiver_operator, 0).call_form.should eq(AdamasV2::CallForm::Receiver)

    index_read = floor_division_parse(["values[0] // divisor"])
    index_operator = floor_division_expect_binary!(index_read)
    floor_division_resolve(index_read, index_operator, 0).call_form.should eq(AdamasV2::CallForm::IndexRead)

    unary = floor_division_parse(["-numerator // denominator"])
    unary_operator = floor_division_expect_binary!(unary)
    floor_division_resolve(unary, unary_operator, 0).name.should eq("-")
  end

  it "uses product precedence and left associativity while preserving operator spans" do
    product = floor_division_parse(["left * middle // right"])
    outer_division = floor_division_expect_binary!(product)
    floor_division_resolve(product, outer_division, 0).name.should eq("*")

    sum = floor_division_parse(["left + middle // right"])
    outer_sum = floor_division_expect_binary!(sum, "+")
    floor_division_resolve(sum, outer_sum, 1).name.should eq("//")

    chained = floor_division_parse(["left // middle // right"])
    outer_division = floor_division_expect_binary!(chained)
    floor_division_resolve(chained, outer_division, 0).name.should eq("//")
    floor_division_source_text(chained, outer_division.name_span.not_nil!).should eq("//")
  end

  it "preserves empty regex atoms and the following sibling expression" do
    result = floor_division_parse(["value = //", "value"])
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    regexes = tree.nodes.select { |node| node.kind.to_s == "RegexLiteral" }
    regexes.size.should eq(1)
    regex = regexes.first
    floor_division_source_text(result, regex.span).should eq("//")
    regex.children.should be_empty
    following = tree.nodes.find do |node|
      node.kind.var? && node.name == "value" && node.span.start_byte > regex.span.end_byte
    end.not_nil!
    floor_division_source_text(result, following.span).should eq("value")
  end

  it "accepts a regex atom as the RHS of floor division" do
    result = floor_division_parse(["value // /pattern/"])
    operator = floor_division_expect_binary!(result)
    rhs = floor_division_resolve(result, operator, 1)
    rhs.kind.to_s.should eq("RegexLiteral")
    floor_division_source_text(result, rhs.span).should eq("/pattern/")
  end

  it "keeps malformed slash-shaped starts and line continuation outside the slice" do
    [
      {"triple slash", ["value///other"]},
      {"compound assignment", ["value//=other"]},
      {"malformed member continuation", ["value.//other"]},
      {"newline before operator", ["value", "// other"]},
      {"comment before operator", ["value # comment", "// other"]},
    ].each do |label, lines|
      result = floor_division_parse(lines)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil, label
    end

    [
      {"newline after operator", ["value //", "other"]},
      {"comment after operator crosses newline", ["value // # comment", "other"]},
    ].each do |label, lines|
      result = floor_division_parse(lines)
      operator = floor_division_expect_binary!(result)
      right = floor_division_resolve(result, operator, 1)
      right.name.should eq("other"), label
      floor_division_source_text(result, right.span).should eq("other"), label
    end
  end

  it "accepts comment trivia after the operator and binds the following expression as RHS" do
    result = floor_division_parse(["value // # comment", "other"])
    operator = floor_division_expect_binary!(result)
    floor_division_resolve(result, operator, 0).name.should eq("value")
    right = floor_division_resolve(result, operator, 1)
    right.name.should eq("other")
    floor_division_source_text(result, right.span).should eq("other")
  end

  it "composes a source-owned receiver-shorthand call on the left of floor division" do
    source = "class FloorDivisionProbe\n  def value\n    @values.map(&.positive?) // 2\n  end\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("floor-division-shorthand-spec", "mem://floor-division/shorthand", "root"),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision).parse
    operator = floor_division_expect_binary!(result)
    tree = result.tree.not_nil!
    left = floor_division_resolve(result, operator, 0)
    left.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    left.name.should eq("map")
    left.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
    right = floor_division_resolve(result, operator, 1)
    right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    right.value.should eq("2")
    shorthand = tree.nodes.select(&.kind.shorthand_block?)
    shorthand.size.should eq(1)
    floor_division_source_text(result, shorthand.first.span).should contain("&.positive?")
    left.children.size.should eq(2)
    left.children[1].should eq(shorthand.first.ref)
  end

  it "does not enable floor division while parsing a method type" do
    source = "class FloorDivisionProbe\n  def value(input : Amount // Amount)\n    input\n  end\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("floor-division-type-spec", "mem://floor-division/type", "root"),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision).parse
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
  end

  it "retains binary multiplication and admits an unbound receiver command splat" do
    product = floor_division_parse(["left * right"])
    star = floor_division_expect_binary!(product, "*")
    floor_division_source_text(product, star.name_span.not_nil!).should eq("*")

    receiver_splat = floor_division_parse(["receiver.amount *1"])
    receiver_splat.status.should eq(AdamasV2::ParseStatus::Complete), receiver_splat.issue.try(&.message)
    tree = receiver_splat.tree.not_nil!
    command = floor_division_method_expression(receiver_splat)
    command.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    command.name.should eq("amount")
    command.call_form.should eq(AdamasV2::CallForm::ReceiverCommandArguments)
    command.children.size.should eq(2)
    floor_division_source_text(receiver_splat, command.span).should eq("receiver.amount *1")
    receiver = tree.resolve(command.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    receiver.name.should eq("receiver")
    splat = tree.resolve(command.children.last)
    splat.kind.should eq(AdamasV2::SyntaxNodeKind::CallArgumentSplat)
    floor_division_source_text(receiver_splat, splat.span).should eq("*1")
    splat.children.size.should eq(1)
    operand = tree.resolve(splat.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    operand.value.should eq("1")

    bound_local_splat = floor_division_parse(["amount = 2", "amount *1"])
    bound_local_splat.status.should eq(AdamasV2::ParseStatus::Unsupported)
    bound_local_splat.tree.should be_nil
  end
end
