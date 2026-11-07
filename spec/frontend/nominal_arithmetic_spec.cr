require "../spec_helper"

private def nominal_arithmetic_result(source : String) : AdamasV2::ParseResult
  unit = AdamasV2::SourceUnitKey.new("nominal-arithmetic-spec", "mem://nominal-arithmetic-spec", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision).parse
end

private def nominal_arithmetic_source_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def nominal_arithmetic_method_expression(result : AdamasV2::ParseResult) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  method = tree.nodes.find(&.kind.method_def?).not_nil!
  body = tree.resolve(method.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  body.children.size.should eq(1)
  tree.resolve(body.children.first)
end

private def nominal_arithmetic_last_method_expression(result : AdamasV2::ParseResult, expected_statements : Int32) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  method = tree.nodes.find(&.kind.method_def?).not_nil!
  body = tree.resolve(method.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  body.children.size.should eq(1)
  expression = tree.resolve(body.children.first)
  if expected_statements > 1
    expression.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    expression.children.size.should eq(expected_statements)
    tree.resolve(expression.children.last)
  else
    expression.kind.should_not eq(AdamasV2::SyntaxNodeKind::Expressions)
    expression
  end
end

describe "nominal arithmetic expressions" do
  it "builds product before sum and preserves operator source spans" do
    source = "class Arithmetic\n  def value\n    1 + 2 * 3 - 4\n  end\nend\n"
    result = nominal_arithmetic_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    subtraction = nominal_arithmetic_method_expression(result)
    subtraction.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    subtraction.call_form.should eq(AdamasV2::CallForm::Operator)
    subtraction.name.should eq("-")
    nominal_arithmetic_source_text(result, subtraction.name_span.not_nil!).should eq("-")

    addition = tree.resolve(subtraction.children.first)
    addition.name.should eq("+")
    nominal_arithmetic_source_text(result, addition.name_span.not_nil!).should eq("+")
    product = tree.resolve(addition.children.last)
    product.name.should eq("*")
    nominal_arithmetic_source_text(result, product.name_span.not_nil!).should eq("*")

    left = tree.resolve(addition.children.first)
    right = tree.resolve(product.children.last)
    nominal_arithmetic_source_text(result, left.span).should eq("1")
    nominal_arithmetic_source_text(result, right.span).should eq("3")
  end

  it "keeps subtraction left-associative and parentheses explicit" do
    left_source = "class Arithmetic\n  def value\n    10 - 3 - 2\n  end\nend\n"
    left_result = nominal_arithmetic_result(left_source)
    left_result.status.should eq(AdamasV2::ParseStatus::Complete), left_result.issue.try(&.message)
    left_tree = left_result.tree.not_nil!
    outer_subtraction = nominal_arithmetic_method_expression(left_result)
    outer_subtraction.name.should eq("-")
    inner_subtraction = left_tree.resolve(outer_subtraction.children.first)
    inner_subtraction.name.should eq("-")
    inner_subtraction.children.map { |ref| left_tree.resolve(ref).value }.should eq(["10", "3"])
    left_tree.resolve(outer_subtraction.children.last).value.should eq("2")

    grouped_source = "class Arithmetic\n  def value\n    10 - (3 - 2)\n  end\nend\n"
    grouped_result = nominal_arithmetic_result(grouped_source)
    grouped_result.status.should eq(AdamasV2::ParseStatus::Complete), grouped_result.issue.try(&.message)
    grouped_tree = grouped_result.tree.not_nil!
    grouped_subtraction = nominal_arithmetic_method_expression(grouped_result)
    grouped_subtraction.name.should eq("-")
    grouped_right = grouped_tree.resolve(grouped_subtraction.children.last)
    grouped_right.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped_tree.resolve(grouped_right.children.first).name.should eq("-")
  end

  it "keeps signed integer payloads and digit spans separate from binary operators" do
    ["1-2", "1 -2", "1- 2", "1 - 2"].each do |expression|
      source = "class Arithmetic\n  def value\n    #{expression}\n  end\nend\n"
      result = nominal_arithmetic_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{expression}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      root = nominal_arithmetic_method_expression(result)
      root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      root.name.should eq("-")
      nominal_arithmetic_source_text(result, root.name_span.not_nil!).should eq("-")
      right = tree.resolve(root.children.last)
      right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      right.value.should eq("2")
      nominal_arithmetic_source_text(result, right.span).should eq("2")
    end

    signed_right = nominal_arithmetic_result("class Arithmetic\n  def value\n    1 + -2\n  end\nend\n")
    signed_right.status.should eq(AdamasV2::ParseStatus::Complete), signed_right.issue.try(&.message)
    signed_tree = signed_right.tree.not_nil!
    plus = nominal_arithmetic_method_expression(signed_right)
    plus.name.should eq("+")
    negative = signed_tree.resolve(plus.children.last)
    negative.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    negative.value.should eq("-2")
    nominal_arithmetic_source_text(signed_right, negative.span).should eq("-2")

    minimum_source = "class Arithmetic\n  def value\n    -9223372036854775808\n  end\nend\n"
    minimum = nominal_arithmetic_result(minimum_source)
    minimum.status.should eq(AdamasV2::ParseStatus::Complete), minimum.issue.try(&.message)
    literal = nominal_arithmetic_method_expression(minimum)
    literal.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    literal.value.should eq("-9223372036854775808")
    nominal_arithmetic_source_text(minimum, literal.span).should eq("-9223372036854775808")

    signed_receiver = nominal_arithmetic_result("class Arithmetic\n  def value\n    1-2.to_i32\n  end\nend\n")
    signed_receiver.status.should eq(AdamasV2::ParseStatus::Complete), signed_receiver.issue.try(&.message)
    signed_receiver_tree = signed_receiver.tree.not_nil!
    subtraction = nominal_arithmetic_method_expression(signed_receiver)
    subtraction.name.should eq("-")
    signed_receiver_tree.resolve(subtraction.children.first).value.should eq("1")
    cast = signed_receiver_tree.resolve(subtraction.children.last)
    cast.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    cast.name.should eq("to_i32")
    cast.call_form.should eq(AdamasV2::CallForm::Receiver)
    nominal_arithmetic_source_text(signed_receiver, cast.name_span.not_nil!).should eq("to_i32")
    signed_receiver_tree.resolve(cast.children.first).value.should eq("2")

    numeric_receiver = nominal_arithmetic_result("class Arithmetic\n  def value\n    2.to_i32\n  end\nend\n")
    numeric_receiver.status.should eq(AdamasV2::ParseStatus::Complete), numeric_receiver.issue.try(&.message)
    numeric_cast = nominal_arithmetic_method_expression(numeric_receiver)
    numeric_cast.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    numeric_cast.name.should eq("to_i32")
    numeric_receiver.tree.not_nil!.resolve(numeric_cast.children.first).value.should eq("2")

    leading_zero_source = "class Arithmetic\n  def value\n    01.to_i32\n  end\nend\n"
    leading_zero_receiver = nominal_arithmetic_result(leading_zero_source)
    leading_zero_receiver.status.should eq(AdamasV2::ParseStatus::Rejected), leading_zero_receiver.issue.try(&.message)
    leading_zero_receiver.tree.should be_nil
    leading_zero_issue = leading_zero_receiver.issue.not_nil!
    leading_zero_issue.code.should eq(AdamasV2::ParseIssueCode::LeadingZeroInteger)
    leading_zero_range = leading_zero_issue.range.as(AdamasV2::RawByteRange)
    leading_zero_start = leading_zero_source.index("01").not_nil!.to_i64
    leading_zero_range.start_byte.should eq(leading_zero_start)
    leading_zero_range.end_byte.should eq(leading_zero_start + 1)

    local_receiver = nominal_arithmetic_result("class Arithmetic\n  def value\n    converted = 2.to_i32\n  end\nend\n")
    local_receiver.status.should eq(AdamasV2::ParseStatus::Complete), local_receiver.issue.try(&.message)
    local_assignment = local_receiver.tree.not_nil!.nodes.find(&.kind.assign?).not_nil!
    local_receiver.tree.not_nil!.resolve(local_assignment.children.last).name.should eq("to_i32")

    default_receiver = nominal_arithmetic_result("class Arithmetic\n  def value(converted : Int32 = 2.to_i32)\n    converted\n  end\nend\n")
    default_receiver.status.should eq(AdamasV2::ParseStatus::Complete), default_receiver.issue.try(&.message)
    default_parameter = default_receiver.tree.not_nil!.nodes.find(&.kind.method_parameter?).not_nil!
    default_value = default_receiver.tree.not_nil!.resolve(default_parameter.children.last)
    default_receiver.tree.not_nil!.resolve(default_value.children.first).name.should eq("to_i32")
  end

  it "parses unary signs through the product tier without folding source spans" do
    source = "class Arithmetic\n  def value\n    - 1 * + 2\n  end\nend\n"
    result = nominal_arithmetic_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    product = nominal_arithmetic_method_expression(result)
    product.name.should eq("*")

    negative = tree.resolve(product.children.first)
    negative.name.should eq("-")
    negative.name_span.should be_nil
    nominal_arithmetic_source_text(result, negative.span).should eq("- 1")
    tree.resolve(negative.children.first).value.should eq("1")

    positive = tree.resolve(product.children.last)
    positive.name.should eq("+")
    positive.name_span.should be_nil
    nominal_arithmetic_source_text(result, positive.span).should eq("+ 2")
    tree.resolve(positive.children.first).value.should eq("2")
  end

  it "uses the same arithmetic grammar in method bodies, arguments, and grouped expressions" do
    source = <<-CRYSTAL
      class Arithmetic
        def value
          combine((1 + 2) * 3, 10 - 4 * 2)
        end
      end
      CRYSTAL
    result = nominal_arithmetic_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = nominal_arithmetic_method_expression(result)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    root.name.should eq("combine")
    root.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    root.children.size.should eq(2)

    first_group = tree.resolve(root.children.first)
    first_group.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    first_group.name.should eq("*")
    grouped_sum = tree.resolve(first_group.children.first)
    grouped_sum.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    tree.resolve(grouped_sum.children.first).name.should eq("+")

    second_argument = tree.resolve(root.children.last)
    second_argument.name.should eq("-")
    tree.resolve(second_argument.children.last).name.should eq("*")
  end

  it "admits shared arithmetic in local, class-variable, Property, and parameter-default values" do
    local = nominal_arithmetic_result("class Arithmetic\n  def value\n    answer = 1 + 2 * 3\n  end\nend\n")
    local.status.should eq(AdamasV2::ParseStatus::Complete), local.issue.try(&.message)
    local_tree = local.tree.not_nil!
    assignment = local_tree.nodes.find(&.kind.assign?).not_nil!
    local_tree.resolve(assignment.children.last).name.should eq("+")

    class_variable = nominal_arithmetic_result("class Arithmetic\n  @@answer = 1 + 2 * 3\nend\n")
    class_variable.status.should eq(AdamasV2::ParseStatus::Complete), class_variable.issue.try(&.message)
    cvar_tree = class_variable.tree.not_nil!
    cvar_assignment = cvar_tree.nodes.find(&.kind.assign?).not_nil!
    cvar_tree.resolve(cvar_assignment.children.last).name.should eq("+")

    property = nominal_arithmetic_result("class Arithmetic\n  property answer : Int32 = 1 + 2 * 3\nend\n")
    property.status.should eq(AdamasV2::ParseStatus::Complete), property.issue.try(&.message)
    property_node = property.tree.not_nil!.nodes.find(&.kind.type_declaration?).not_nil!
    property_tree = property.tree.not_nil!
    property_tree.resolve(property_node.children.last).name.should eq("+")

    default = nominal_arithmetic_result("class Arithmetic\n  def value(answer : Int32 = 1 + 2 * 3)\n    answer\n  end\nend\n")
    default.status.should eq(AdamasV2::ParseStatus::Complete), default.issue.try(&.message)
    default_tree = default.tree.not_nil!
    parameter = default_tree.nodes.find(&.kind.method_parameter?).not_nil!
    default_node = default_tree.resolve(parameter.children.last)
    default_tree.resolve(default_node.children.first).name.should eq("+")
  end

  it "admits operator expressions in constant initializers and keeps unsupported operators guarded" do
    constant_source = "class Arithmetic\n  Answer = 1 + 2\nend\n"
    constant = nominal_arithmetic_result(constant_source)
    constant.status.should eq(AdamasV2::ParseStatus::Complete), constant.issue.try(&.message)
    constant_tree = constant.tree.not_nil!
    constant_assignment = constant_tree.nodes.find do |node|
      node.kind.assign? && constant_tree.resolve(node.children.first).kind.path?
    end.not_nil!
    constant_value = constant_tree.resolve(constant_assignment.children.last)
    constant_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    constant_value.call_form.should eq(AdamasV2::CallForm::Operator)
    constant_value.name.should eq("+")
    nominal_arithmetic_source_text(constant, constant_value.name_span.not_nil!).should eq("+")
    nominal_arithmetic_source_text(constant, constant_value.span).should eq("1 + 2")

    floor_division_source = "class Arithmetic\n  def value\n    1 // 2\n  end\nend\n"
    floor_division = nominal_arithmetic_result(floor_division_source)
    floor_division.status.should eq(AdamasV2::ParseStatus::Complete), floor_division.issue.try(&.message)
    floor_tree = floor_division.tree.not_nil!
    floor_root = nominal_arithmetic_method_expression(floor_division)
    floor_root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    floor_root.call_form.should eq(AdamasV2::CallForm::Operator)
    floor_root.name.should eq("//")
    nominal_arithmetic_source_text(floor_division, floor_root.name_span.not_nil!).should eq("//")
    floor_root.children.size.should eq(2)
    floor_left = floor_tree.resolve(floor_root.children.first)
    floor_left.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    floor_left.value.should eq("1")
    nominal_arithmetic_source_text(floor_division, floor_left.span).should eq("1")
    floor_right = floor_tree.resolve(floor_root.children.last)
    floor_right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    floor_right.value.should eq("2")
    nominal_arithmetic_source_text(floor_division, floor_right.span).should eq("2")
    nominal_arithmetic_source_text(floor_division, floor_root.span).should eq("1 // 2")

    ["1..", "1..2"].each_with_index do |expression, index|
      source = "class Arithmetic\n  def value\n    #{expression}\n  end\nend\n"
      result = nominal_arithmetic_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{expression}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      range = tree.nodes.find(&.kind.range_literal?).not_nil!
      range.value.should eq("..")
      endpoints = range.children.map { |ref| tree.resolve(ref) }
      endpoints.size.should eq(2)
      endpoints[0].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      endpoints[0].value.should eq("1")
      if index == 0
        endpoints[1].kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
      else
        endpoints[1].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        endpoints[1].value.should eq("2")
      end
    end

    {"1.0", "1.2"}.each do |expression|
      source = "class Arithmetic\n  def value\n    #{expression}\n  end\nend\n"
      result = nominal_arithmetic_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      literal = nominal_arithmetic_method_expression(result)
      literal.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      literal.integer_literal.should be_nil
      literal.float_literal.not_nil!.raw_spelling.should eq(expression)
      nominal_arithmetic_source_text(result, literal.span).should eq(expression)
    end

    {
      {"1.5+2.5", "+", "1.5", "2.5"},
      {"1.5-2.5", "-", "1.5", "2.5"},
      {"1+2.5", "+", "1", "2.5"},
    }.each do |row|
      expression, operator, left_source, right_source = row
      source = "class Arithmetic\n  def value\n    #{expression}\n  end\nend\n"
      result = nominal_arithmetic_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{expression}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      root = nominal_arithmetic_method_expression(result)
      root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      root.call_form.should eq(AdamasV2::CallForm::Operator)
      root.name.should eq(operator)
      nominal_arithmetic_source_text(result, root.name_span.not_nil!).should eq(operator)
      nominal_arithmetic_source_text(result, root.span).should eq(expression)
      left, right = root.children.map { |ref| tree.resolve(ref) }
      [left, right].zip([left_source, right_source]).each do |node, expected_source|
        nominal_arithmetic_source_text(result, node.span).should eq(expected_source)
        if expected_source.includes?('.')
          node.integer_literal.should be_nil
          node.float_literal.not_nil!.raw_spelling.should eq(expected_source)
          node.float_literal.not_nil!.kind.should eq(AdamasV2::FloatLiteralKind::Float64)
        else
          node.integer_literal.should_not be_nil
          node.float_literal.should be_nil
        end
      end
    end

    continued_addition = nominal_arithmetic_result("class Arithmetic\n  def value\n    1 +\n2\n  end\nend\n")
    continued_addition.status.should eq(AdamasV2::ParseStatus::Complete), continued_addition.issue.try(&.message)
    continued_tree = continued_addition.tree.not_nil!
    continued_root = nominal_arithmetic_method_expression(continued_addition)
    continued_root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    continued_root.call_form.should eq(AdamasV2::CallForm::Operator)
    continued_root.name.should eq("+")
    continued_root.children.size.should eq(2)
    continued_tree.resolve(continued_root.children.first).value.should eq("1")
    continued_tree.resolve(continued_root.children.last).value.should eq("2")
    nominal_arithmetic_source_text(continued_addition, continued_root.name_span.not_nil!).should eq("+")

    {
      {"1 / 2", "/"},
      {"1 % 2", "%"},
      {"1 *\n2", "*"},
    }.each do |expression, operator|
      source = "class Arithmetic\n  def value\n    #{expression}\n  end\nend\n"
      result = nominal_arithmetic_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{expression}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      call = nominal_arithmetic_method_expression(result)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.call_form.should eq(AdamasV2::CallForm::Operator)
      call.name.should eq(operator)
      call.children.size.should eq(2)
      nominal_arithmetic_source_text(result, call.span).should eq(expression)
      nominal_arithmetic_source_text(result, call.name_span.not_nil!).should eq(operator)
      operands = call.children.map { |ref| tree.resolve(ref) }
      nominal_arithmetic_source_text(result, operands.first.span).should eq("1")
      nominal_arithmetic_source_text(result, operands.last.span).should eq("2")
    end

    unsupported_float = nominal_arithmetic_result("class Arithmetic\n  def value\n    1.\n  end\nend\n")
    unsupported_float.status.should eq(AdamasV2::ParseStatus::Unsupported)
    unsupported_float.tree.should be_nil

    numeric_nil_predicate = nominal_arithmetic_result("class Arithmetic\n  def value\n    2.nil?\n  end\nend\n")
    numeric_nil_predicate.status.should eq(AdamasV2::ParseStatus::Unsupported)
    numeric_nil_predicate.tree.should be_nil
  end

  it "parses a UInt32 literal as the receiver of an ordinary method call" do
    result = nominal_arithmetic_result("class Arithmetic\n  def value\n    1_u32.to_i32\n  end\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    number = tree.nodes.find(&.kind.number_literal?).not_nil!
    number.integer_literal.not_nil!.kind.should eq(AdamasV2::IntegerLiteralKind::DecimalUInt32)
    number.integer_literal.not_nil!.value.should eq(1_u64)
    receiver_call = nominal_arithmetic_method_expression(result)
    receiver_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    receiver_call.name.should eq("to_i32")
    tree.resolve(receiver_call.children.first).ref.should eq(number.ref)
  end

  it "parses prefix not over nominal values with source-owned operand and grouping" do
    source = <<-CRYSTAL
      class ParentSlot
        def could_affect?(parent_slot_id : Int64, name : String) : Bool
          (!@parent_slot_id || @parent_slot_id == parent_slot_id) && @all_names
        end
      end
      CRYSTAL
    result = nominal_arithmetic_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method_expression = nominal_arithmetic_method_expression(result)
    method_expression.kind.should eq(AdamasV2::SyntaxNodeKind::And)

    left = tree.resolve(method_expression.children.first)
    left.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped_or = tree.resolve(left.children.first)
    grouped_or.kind.should eq(AdamasV2::SyntaxNodeKind::Or)

    negation = tree.nodes.find { |node| node.kind.to_s == "Not" }.not_nil!
    negation.children.size.should eq(1)
    operand = tree.resolve(negation.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    operand.name.should eq("@parent_slot_id")
    negation.span.start_byte.should eq(source.index("!@parent_slot_id").not_nil!.to_i64)
    negation.span.end_byte.should eq(operand.span.end_byte)
    nominal_arithmetic_source_text(result, negation.span).should eq("!@parent_slot_id")
  end

  it "keeps nominal nil and initialized local bindings as ordinary not operands" do
    nil_control = nominal_arithmetic_result("class PrefixNot\n  def empty? : Bool\n    nil\n  end\nend\n")
    nil_control.status.should eq(AdamasV2::ParseStatus::Complete), nil_control.issue.try(&.message)

    nil_result = nominal_arithmetic_result("class PrefixNot\n  def empty? : Bool\n    !nil\n  end\nend\n")
    nil_result.status.should eq(AdamasV2::ParseStatus::Complete), nil_result.issue.try(&.message)
    nil_tree = nil_result.tree.not_nil!
    nil_not = nil_tree.nodes.find { |node| node.kind.to_s == "Not" }.not_nil!
    nil_tree.resolve(nil_not.children.first).kind.to_s.should eq("NilLiteral")

    local_control = nominal_arithmetic_result("class PrefixNot\n  def value\n    value = @parent_slot_id\n    value\n  end\nend\n")
    local_control.status.should eq(AdamasV2::ParseStatus::Complete), local_control.issue.try(&.message)

    local = nominal_arithmetic_result("class PrefixNot\n  def value\n    value = @parent_slot_id\n    !value\n  end\nend\n")
    local.status.should eq(AdamasV2::ParseStatus::Complete), local.issue.try(&.message)
    local_tree = local.tree.not_nil!
    local_not = nominal_arithmetic_last_method_expression(local, 2)
    local_not.kind.to_s.should eq("Not")
    local_operand = local_tree.resolve(local_not.children.first)
    local_operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    local_operand.name.should eq("value")
  end

  it "keeps prefix not around existing nominal receiver and attached-block expressions" do
    shorthand = nominal_arithmetic_result("class PrefixNot\n  def value\n    !@values.map(&.positive?)\n  end\nend\n")
    shorthand.status.should eq(AdamasV2::ParseStatus::Complete), shorthand.issue.try(&.message)
    shorthand_tree = shorthand.tree.not_nil!
    shorthand_not = shorthand_tree.nodes.find { |node| node.kind.to_s == "Not" }.not_nil!
    shorthand_call = shorthand_tree.resolve(shorthand_not.children.first)
    shorthand_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    shorthand_call.name.should eq("map")
    shorthand_tree.nodes.any?(&.kind.shorthand_block?).should be_true

    attached = nominal_arithmetic_result("class PrefixNot\n  def value\n    !@values.each do |value|\n      value\n    end\n  end\nend\n")
    attached.status.should eq(AdamasV2::ParseStatus::Complete), attached.issue.try(&.message)
    attached_tree = attached.tree.not_nil!
    attached_not = attached_tree.nodes.find { |node| node.kind.to_s == "Not" }.not_nil!
    attached_call = attached_tree.resolve(attached_not.children.first)
    attached_call.kind.to_s.should eq("CallWithBlock")
    attached_call.name.should be_nil
  end

  it "composes receiver shorthand in binary operand slots while retaining unary refusal" do
    [
      {"@values.map(&.positive?) + 1", "+", true, "1"},
      {"1 + @values.map(&.positive?)", "+", false, "1"},
      {"@values.map(&.positive?)-1", "-", true, "1"},
      {"@values.map(&.positive?) * 2", "*", true, "2"},
    ].each do |expression, expected_operator, shorthand_on_left, literal|
      source = "class Arithmetic\n  def value\n    #{expression}\n  end\nend\n"
      result = nominal_arithmetic_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{expression}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      operator = nominal_arithmetic_method_expression(result)
      operator.kind.should eq(AdamasV2::SyntaxNodeKind::Call), expression
      operator.call_form.should eq(AdamasV2::CallForm::Operator), expression
      operator.name.should eq(expected_operator), expression
      operator.children.size.should eq(2), expression
      operator_span = operator.name_span.not_nil!
      nominal_arithmetic_source_text(result, operator_span).should eq(expected_operator), expression

      shorthand_slot = shorthand_on_left ? 0 : 1
      shorthand_call = tree.resolve(operator.children[shorthand_slot])
      shorthand_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call), expression
      shorthand_call.name.should eq("map"), expression
      shorthand_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand), expression
      literal_node = tree.resolve(operator.children[shorthand_on_left ? 1 : 0])
      literal_node.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), expression
      literal_node.value.should eq(literal), expression
      shorthand = tree.nodes.select(&.kind.shorthand_block?)
      shorthand.size.should eq(1), expression
      nominal_arithmetic_source_text(result, shorthand.first.span).should contain("&.positive?"), expression
      shorthand_call.children.size.should eq(2), expression
      shorthand_call.children[1].should eq(shorthand.first.ref), expression
    end

    unary = nominal_arithmetic_result("class Arithmetic\n  def value\n    -@values.map(&.positive?)\n  end\nend\n")
    unary.status.should eq(AdamasV2::ParseStatus::Unsupported)
    unary.tree.should be_nil
  end

  it "keeps signed receiver command arguments separate from binary arithmetic" do
    source = "class Arithmetic\n  def value\n    obj.foo -1\n  end\nend\n"
    result = nominal_arithmetic_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    command = nominal_arithmetic_method_expression(result)
    command.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    command.call_form.should eq(AdamasV2::CallForm::ReceiverCommandArguments)
    command.name.should eq("foo")
    command.children.size.should eq(2)
    nominal_arithmetic_source_text(result, command.span).should eq("obj.foo -1")
    nominal_arithmetic_source_text(result, command.name_span.not_nil!).should eq("foo")

    receiver = tree.resolve(command.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    receiver.call_form.should eq(AdamasV2::CallForm::Implicit)
    receiver.name.should eq("obj")
    receiver.children.should be_empty
    nominal_arithmetic_source_text(result, receiver.span).should eq("obj")

    argument = tree.resolve(command.children.last)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    argument.value.should eq("-1")
    nominal_arithmetic_source_text(result, argument.span).should eq("-1")
    has_binary_operator = tree.nodes.any? do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Operator
    end
    has_binary_operator.should be_false

    subtraction_source = "class Arithmetic\n  def value\n    obj.foo - 1\n  end\nend\n"
    subtraction_result = nominal_arithmetic_result(subtraction_source)
    subtraction_result.status.should eq(AdamasV2::ParseStatus::Complete), subtraction_result.issue.try(&.message)
    subtraction_tree = subtraction_result.tree.not_nil!
    subtraction = nominal_arithmetic_method_expression(subtraction_result)
    subtraction.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    subtraction.call_form.should eq(AdamasV2::CallForm::Operator)
    subtraction.name.should eq("-")
    nominal_arithmetic_source_text(subtraction_result, subtraction.span).should eq("obj.foo - 1")
    nominal_arithmetic_source_text(subtraction_result, subtraction.name_span.not_nil!).should eq("-")
    receiver_call = subtraction_tree.resolve(subtraction.children.first)
    receiver_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    receiver_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    receiver_call.name.should eq("foo")
    receiver_argument = subtraction_tree.resolve(subtraction.children.last)
    receiver_argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    receiver_argument.value.should eq("1")
    nominal_arithmetic_source_text(subtraction_result, receiver_argument.span).should eq("1")
  end

  it "keeps an unbound receiver command splat distinct from binary multiplication" do
    source = "class Arithmetic\n  def value\n    obj.foo *1\n  end\nend\n"
    result = nominal_arithmetic_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    command = nominal_arithmetic_method_expression(result)
    command.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    command.name.should eq("foo")
    command.call_form.should eq(AdamasV2::CallForm::ReceiverCommandArguments)
    command.children.size.should eq(2)
    nominal_arithmetic_source_text(result, command.span).should eq("obj.foo *1")

    receiver = tree.resolve(command.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    receiver.name.should eq("obj")
    receiver.call_form.should eq(AdamasV2::CallForm::Implicit)
    splat = tree.resolve(command.children.last)
    splat.kind.should eq(AdamasV2::SyntaxNodeKind::CallArgumentSplat)
    nominal_arithmetic_source_text(result, splat.span).should eq("*1")
    splat.children.size.should eq(1)
    operand = tree.resolve(splat.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    operand.value.should eq("1")
    nominal_arithmetic_source_text(result, operand.span).should eq("1")
  end

  it "keeps bound-local splat arguments outside binary arithmetic" do
    result = nominal_arithmetic_result("class Arithmetic\n  def value\n    foo = 2\n    foo *1\n  end\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
  end

  it "retains binary arithmetic for adjacent, explicitly spaced, and completed calls" do
    [
      {"obj.foo-1", "receiver adjacent subtraction"},
      {"obj.foo * 1", "receiver spaced multiplication"},
      {"obj.foo*1", "receiver adjacent multiplication"},
      {"foo() -2", "completed direct call subtraction"},
      {"foo() *2", "completed direct call multiplication"},
      {"foo(1) -2", "completed argument call subtraction"},
      {"obj.foo() -2", "completed receiver call subtraction"},
      {"obj.foo() *2", "completed receiver call multiplication"},
    ].each do |expression, label|
      source = "class Arithmetic\n  def value\n    #{expression}\n  end\nend\n"
      result = nominal_arithmetic_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      expression_node = nominal_arithmetic_method_expression(result)
      expression_node.kind.should eq(AdamasV2::SyntaxNodeKind::Call), label
      expression_node.call_form.should eq(AdamasV2::CallForm::Operator), label
    end
  end

  it "retains binary arithmetic after a bound local" do
    [
      {"foo -1", "bound-local adjacent subtraction"},
      {"foo * 1", "bound-local spaced multiplication"},
      {"foo*1", "bound-local adjacent multiplication"},
    ].each do |expression, label|
      source = "class Arithmetic\n  def value\n    foo = 2\n    #{expression}\n  end\nend\n"
      result = nominal_arithmetic_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      expression_node = nominal_arithmetic_last_method_expression(result, 2)
      expression_node.kind.should eq(AdamasV2::SyntaxNodeKind::Call), label
      expression_node.call_form.should eq(AdamasV2::CallForm::Operator), label
    end
  end
end
