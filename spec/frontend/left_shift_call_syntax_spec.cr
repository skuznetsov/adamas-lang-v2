require "../spec_helper"

private def left_shift_parse(expression : String) : AdamasV2::ParseResult
  source = "class LeftShiftCallProbe\n  def append(left, middle, right, components, path_value, value)\n    #{expression}\n  end\nend\n"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("left-shift-call-spec", "mem://left-shift-call/spec", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision).parse
end

private def left_shift_statement(result : AdamasV2::ParseResult) : AdamasV2::SyntaxNode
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

private def left_shift_child(result : AdamasV2::ParseResult, node : AdamasV2::SyntaxNode, index : Int32) : AdamasV2::SyntaxNode
  result.tree.not_nil!.resolve(node.children[index])
end

private def left_shift_expect_operator!(result : AdamasV2::ParseResult, name : String = "<<") : AdamasV2::SyntaxNode
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.tree.should_not be_nil
  node = left_shift_statement(result)
  node.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  node.call_form.should eq(AdamasV2::CallForm::Operator)
  node.name.should eq(name)
  node.children.size.should eq(2)
  operator_span = node.name_span.not_nil!
  String.new(result.revision.bytes[operator_span.start_byte.to_i...operator_span.end_byte.to_i]).should eq(name)
  node
end

describe "bounded binary left-shift syntax" do
  it "admits the production-shaped local operator after a completed assignment" do
    result = left_shift_parse("components = path_value.parents\ncomponents << path_value")
    shift = left_shift_expect_operator!(result)
    left = left_shift_child(result, shift, 0)
    right = left_shift_child(result, shift, 1)
    left.name.should eq("components")
    right.name.should eq("path_value")
  end

  it "admits adjacent and horizontal-tab operator corridors" do
    adjacent_result = left_shift_parse("left<<right")
    adjacent = left_shift_expect_operator!(adjacent_result)
    adjacent_operator_start = String.new(adjacent_result.revision.bytes).index("left<<right").not_nil!.to_i64 + "left".bytesize
    adjacent.name_span.not_nil!.start_byte.should eq(adjacent_operator_start)
    adjacent.name_span.not_nil!.end_byte.should eq(adjacent_operator_start + 2_i64)

    tabbed_result = left_shift_parse("left\t<<\tright")
    tabbed = left_shift_expect_operator!(tabbed_result)
    tabbed_operator_start = String.new(tabbed_result.revision.bytes).index("left\t<<\tright").not_nil!.to_i64 + "left\t".bytesize
    tabbed.name_span.not_nil!.start_byte.should eq(tabbed_operator_start)
    tabbed.name_span.not_nil!.end_byte.should eq(tabbed_operator_start + 2_i64)
    left_shift_child(tabbed_result, tabbed, 0).name.should eq("left")
    left_shift_child(tabbed_result, tabbed, 1).name.should eq("right")
  end

  it "keeps arithmetic tighter and bitwise and looser, with left association" do
    arithmetic_result = left_shift_parse("left + middle << right")
    arithmetic_left = left_shift_expect_operator!(arithmetic_result)
    left_shift_child(arithmetic_result, arithmetic_left, 0).name.should eq("+")

    right_arithmetic_result = left_shift_parse("left << middle * right")
    right_arithmetic = left_shift_expect_operator!(right_arithmetic_result)
    left_shift_child(right_arithmetic_result, right_arithmetic, 1).name.should eq("*")

    and_left_result = left_shift_parse("left << middle & right")
    and_left_result.status.should eq(AdamasV2::ParseStatus::Complete), and_left_result.issue.try(&.message)
    and_left = left_shift_statement(and_left_result)
    and_left.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    and_left.name.should eq("&")
    left_shift_child(and_left_result, and_left, 0).name.should eq("<<")

    chained_result = left_shift_parse("left << middle << right")
    chained = left_shift_expect_operator!(chained_result)
    left_shift_child(chained_result, chained, 0).name.should eq("<<")

    grouped_result = left_shift_parse("(left + middle) << (right)")
    grouped = left_shift_expect_operator!(grouped_result)
    left_shift_child(grouped_result, grouped, 0).kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    left_shift_child(grouped_result, grouped, 1).kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
  end

  it "preserves the new precedence inside unparenthesized calls and named arguments" do
    direct = left_shift_parse("consume left + middle << right")
    direct.status.should eq(AdamasV2::ParseStatus::Complete), direct.issue.try(&.message)
    direct_tree = direct.tree.not_nil!
    direct_shift = direct_tree.nodes.find { |node| node.kind.call? && node.name == "<<" }.not_nil!
    direct_left = direct_tree.resolve(direct_shift.children.first)
    direct_left.name.should eq("+")
    consume = direct_tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    consume.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    direct_tree.resolve(consume.children.first).ref.should eq(direct_shift.ref)

    named = left_shift_parse("consume(value: left + middle << right)")
    named.status.should eq(AdamasV2::ParseStatus::Complete), named.issue.try(&.message)
    named_tree = named.tree.not_nil!
    named_shift = named_tree.nodes.find { |node| node.kind.call? && node.name == "<<" }.not_nil!
    named_tree.resolve(named_shift.children.first).name.should eq("+")
    named_consume = named_tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    named_consume.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    named_argument = named_tree.resolve(named_consume.children.first)
    named_argument.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    named_tree.resolve(named_argument.children.first).ref.should eq(named_shift.ref)
  end

  it "admits a spaced negative RHS without treating it as a heredoc opener" do
    result = left_shift_parse("left << -2")
    shift = left_shift_expect_operator!(result)
    left_shift_child(result, shift, 1).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  end

  it "admits compound left shift and keeps unrelated or incomplete forms outside this slice" do
    compound = left_shift_parse("left <<= right")
    compound.status.should eq(AdamasV2::ParseStatus::Complete), compound.issue.try(&.message)
    compound_tree = compound.tree.not_nil!
    compound_write = compound_tree.nodes.find(&.kind.op_assign?).not_nil!
    compound_write.name.should eq("<<")
    compound_write.children.size.should eq(2)
    compound_target = compound_tree.resolve(compound_write.children.first)
    compound_target.name.should eq("left")
    compound_operator = compound_write.name_span.not_nil!
    compound_operator.start_byte.should eq(String.new(compound.revision.bytes).index("<<=").not_nil!.to_i64)
    compound_operator.end_byte.should eq(compound_operator.start_byte + 3_i64)

    right_shift_result = left_shift_parse("left >> right")
    right_shift = left_shift_expect_operator!(right_shift_result, ">>")
    left_shift_child(right_shift_result, right_shift, 0).name.should eq("left")
    left_shift_child(right_shift_result, right_shift, 1).name.should eq("right")

    [
      "left <<< right",
      "left <<-TAG",
      "left <<",
      "<< right",
    ].each do |expression|
      result = left_shift_parse(expression)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), expression
      result.tree.should be_nil, expression
    end
  end

  it "rejects trivia before the operator and authenticates trivia after it" do
    ["left # note\n<< right", "left\n<< right"].each do |expression|
      result = left_shift_parse(expression)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), expression
      result.tree.should be_nil, expression
    end

    ["left << # note\nright", "left <<\nright"].each do |expression|
      result = left_shift_parse(expression)
      shift = left_shift_expect_operator!(result)
      String.new(result.revision.bytes[shift.span.start_byte.to_i...shift.span.end_byte.to_i]).should eq(expression)
      String.new(result.revision.bytes[shift.name_span.not_nil!.start_byte.to_i...shift.name_span.not_nil!.end_byte.to_i]).should eq("<<")
      left_shift_child(result, shift, 0).name.should eq("left")
      left_shift_child(result, shift, 1).name.should eq("right")
    end
  end

  it "gives a block after a shift expression to its right operand" do
    [
      "components << build do\n  value\nend",
      "components << build { value }",
    ].each do |expression|
      result = left_shift_parse(expression)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{expression}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      with_block = tree.nodes.select(&.kind.call_with_block?)
      with_block.size.should eq(1), expression
      tree.resolve(with_block.first.children.first).name.should eq("build"), expression
      shift = tree.nodes.find { |node| node.kind.call? && node.name == "<<" }.not_nil!
      shift.children.last.should eq(with_block.first.ref), expression
    end

    # Crystal reads a call here too, although `value` is a local variable.
    result = left_shift_parse("components << value do\n  value\nend")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
  end

  it "preserves shift precedence inside an unparenthesized command named argument" do
    result = left_shift_parse("consume value: left + middle << right")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    consume = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    consume.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    consume.children.size.should eq(1)

    named = tree.resolve(consume.children.first)
    named.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    named.name.should eq("value")
    value = tree.resolve(named.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    value.name.should eq("<<")
    value.call_form.should eq(AdamasV2::CallForm::Operator)
    value_left = tree.resolve(value.children.first)
    value_left.name.should eq("+")
    tree.resolve(value_left.children.first).name.should eq("left")
    tree.resolve(value_left.children.last).name.should eq("middle")
    tree.resolve(value.children.last).name.should eq("right")

    value_text = "left + middle << right"
    value_start = String.new(result.revision.bytes).index(value_text).not_nil!.to_i64
    value.span.start_byte.should eq(value_start)
    value.span.end_byte.should eq(value_start + value_text.bytesize.to_i64)
  end

  it "admits the tokenized shift operator as a method name with its exact span" do
    source = "class LeftShiftCallProbe\n  def <<(right : Int32) : Int32\n    right\n  end\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("left-shift-definition-spec", "mem://left-shift-call/definition", "root"),
      source.to_slice,
    )
    result = AdamasV2::Parser.new(revision).parse
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    definition = tree.nodes.find(&.kind.method_def?).not_nil!
    definition.name.should eq("<<")
    name_span = definition.name_span.not_nil!
    name_span.validate_for!(revision)
    name_start = source.index("<<").not_nil!.to_i64
    name_span.start_byte.should eq(name_start)
    name_span.end_byte.should eq(name_start + 2_i64)
    String.new(revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq("<<")
  end
end
