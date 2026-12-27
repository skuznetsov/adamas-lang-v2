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

private def binary_operator_tier_rebased_operator_tree(
  original_source : String,
  operator : String,
  source : String,
  left_start : Int64,
  operator_start : Int64,
  operator_end : Int64,
  right_start : Int64,
) : AdamasV2::SyntaxTree
  parsed = binary_operator_tier_parse(original_source)
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  original_tree = parsed.tree.not_nil!
  original_call = original_tree.resolve(parsed.root.not_nil!)
  original_left = original_tree.resolve(original_call.children.first)
  original_right = original_tree.resolve(original_call.children.last)

  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("binary-operator-tier-forgery", "mem://binary-operator-tier-forgery", "root"),
    source.to_slice,
  )
  arena = AdamasV2::ArenaId.create(revision, "binary-operator-tier-forgery")
  left_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  right_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  call_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  left_span = AdamasV2::SourceSpan.new(revision, left_start, left_start + 1)
  operator_span = AdamasV2::SourceSpan.new(revision, operator_start, operator_end)
  right_span = AdamasV2::SourceSpan.new(revision, right_start, right_start + 1)
  call_span = AdamasV2::SourceSpan.new(revision, left_start, right_start + 1)

  left = AdamasV2::SyntaxNode.new(
    left_ref,
    original_left.kind,
    left_span,
    original_left.name,
    original_left.value,
    [] of AdamasV2::NodeRef,
    integer_literal: original_left.integer_literal,
  )
  call = AdamasV2::SyntaxNode.new(
    call_ref,
    AdamasV2::SyntaxNodeKind::Call,
    call_span,
    operator,
    nil,
    [left_ref, right_ref],
    call_form: AdamasV2::CallForm::Operator,
    name_span: operator_span,
  )
  right = AdamasV2::SyntaxNode.new(
    right_ref,
    original_right.kind,
    right_span,
    original_right.name,
    original_right.value,
    [] of AdamasV2::NodeRef,
    integer_literal: original_right.integer_literal,
  )
  AdamasV2::SyntaxTree.new(revision, arena, call_ref, [left, right, call])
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
  it "keeps triple-equal distinct from equality in an overloaded method body" do
    equality_source = "class EqualityControl\n  def equal(other)\n    self == other.raw\n  end\nend\n"
    equality_result = binary_operator_tier_parse(equality_source)
    equality_result.status.should eq(AdamasV2::ParseStatus::Complete), equality_result.issue.try(&.message)
    equality_call = binary_operator_tier_method_expression(equality_result)
    equality_call.call_form.should eq(AdamasV2::CallForm::Operator)
    equality_call.name.should eq("==")
    binary_operator_tier_text(equality_result, equality_call.name_span.not_nil!).should eq("==")

    source = "class TripleEqual\n  def ===(other)\n    self === other.raw\n  end\nend\n"
    result = binary_operator_tier_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    triple_method = tree.nodes.find { |node| node.kind.method_def? && node.name == "===" }.not_nil!
    triple_name = triple_method.name_span.not_nil!
    binary_operator_tier_text(result, triple_name).should eq("===")
    binary_operator_tier_text(result, triple_name).size.should eq(3)

    triple_body = tree.resolve(triple_method.children.last)
    triple_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    triple_call = tree.resolve(triple_body.children.first)
    triple_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    triple_call.call_form.should eq(AdamasV2::CallForm::Operator)
    triple_call.name.should eq("===")
    binary_operator_tier_text(result, triple_call.name_span.not_nil!).should eq("===")
    tree.resolve(triple_call.children.first).name.should eq("self")
    raw_call = tree.resolve(triple_call.children.last)
    raw_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    raw_call.name.should eq("raw")
    raw_receiver = tree.resolve(raw_call.children.first)
    raw_receiver.kind.var?.should be_true
    raw_receiver.name.should eq("other")
  end

  it "keeps === as an exact receiver method name with the ordinary receiver-call form" do
    source = "class TripleEqualReceiver\n  def compare(value, other)\n    value.===(other)\n  end\nend\n"
    result = binary_operator_tier_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    call = binary_operator_tier_method_expression(result)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("===")
    binary_operator_tier_text(result, call.name_span.not_nil!).should eq("===")
    receiver = tree.resolve(call.children.first)
    receiver.kind.var?.should be_true
    receiver.name.should eq("value")
    argument = tree.resolve(call.children.last)
    argument.kind.var?.should be_true
    argument.name.should eq("other")
  end

  it "continues a comparison operand after a newline following the operator" do
    same_line = binary_operator_tier_parse("left == right")
    same_line.status.should eq(AdamasV2::ParseStatus::Complete), same_line.issue.try(&.message)

    continued = binary_operator_tier_parse("left ==\n right")
    continued.status.should eq(AdamasV2::ParseStatus::Complete), continued.issue.try(&.message)
    call = continued.tree.not_nil!.resolve(continued.root.not_nil!)
    call.name.should eq("==")
    call.call_form.should eq(AdamasV2::CallForm::Operator)
    continued.tree.not_nil!.resolve(call.children.first).name.should eq("left")
    continued.tree.not_nil!.resolve(call.children.last).name.should eq("right")
  end

  it "continues all comparison operators across Pin-measured trivia with bound operands" do
    operators = {"==", "!=", "===", "<", "<=", ">", ">="}
    continuations = {
      "\n      ",
      "\r\n      ",
      " # continuation\n      ",
      " # continuation\r\n      ",
      "\n\n      ",
    }

    operators.each do |operator|
      operator_continuations = if operator == "==="
                                 ["\n      ", "\r\n      ", " # continuation\n      "]
                               else
                                 continuations
                               end
      operator_continuations.each do |continuation|
        source = "class Compare\n  def check(left : Int32, right : Int32) : Bool\n    left #{operator}#{continuation}right\n  end\nend\n"
        result = binary_operator_tier_parse(source)
        label = "#{operator.inspect}#{continuation.inspect}"
        result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"

        call = binary_operator_tier_method_expression(result)
        call.call_form.should eq(AdamasV2::CallForm::Operator), label
        call.name.should eq(operator), label
        call.children.size.should eq(2), label
        binary_operator_tier_text(result, call.name_span.not_nil!).should eq(operator), label
        binary_operator_tier_text(result, call.span).should eq("left #{operator}#{continuation}right"), label

        tree = result.tree.not_nil!
        left = tree.resolve(call.children.first)
        left.kind.var?.should be_true, label
        left.name.should eq("left"), label
        binary_operator_tier_text(result, left.span).should eq("left"), label
        right = tree.resolve(call.children.last)
        right.kind.var?.should be_true, label
        right.name.should eq("right"), label
        binary_operator_tier_text(result, right.span).should eq("right"), label
      end
    end
  end

  it "keeps a continued comparison in the if condition and preserves its branches and end" do
    {"==", "==="}.each do |operator|
      source = "class Compare\n  def check(left : Int32, right : Int32) : Bool\n    if left #{operator}\n      right\n      true\n    else\n      false\n    end\n  end\nend\n"
      result = binary_operator_tier_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

      tree = result.tree.not_nil!
      control = binary_operator_tier_method_expression(result)
      control.kind.should eq(AdamasV2::SyntaxNodeKind::If)
      control.children.size.should eq(3)
      condition = tree.resolve(control.children[0])
      condition.name.should eq(operator)
      binary_operator_tier_text(result, condition.name_span.not_nil!).should eq(operator)
      binary_operator_tier_text(result, condition.span).should eq("left #{operator}\n      right")
      tree.resolve(condition.children.first).name.should eq("left")
      tree.resolve(condition.children.last).name.should eq("right")
      binary_operator_tier_text(result, tree.resolve(control.children[1]).span).should eq("true")
      binary_operator_tier_text(result, tree.resolve(control.children[2]).span).should eq("false")
      binary_operator_tier_text(result, control.end_span.not_nil!).should eq("end")
    end
  end

  it "authenticates continued operator RHS trivia without permitting it before the operator" do
    continued = binary_operator_tier_rebased_operator_tree(
      "1 < 2",
      "<",
      "1 <\n2",
      0_i64,
      2_i64,
      3_i64,
      4_i64,
    )
    continued_call = continued.resolve(continued.root)
    continued_call.name.should eq("<")
    String.new(continued.revision.bytes[
      continued_call.span.start_byte.to_i...continued_call.span.end_byte.to_i,
    ]).should eq("1 <\n2")

    expect_raises(ArgumentError) do
      binary_operator_tier_rebased_operator_tree(
        "1 < 2",
        "<",
        "1\n< 2",
        0_i64,
        2_i64,
        3_i64,
        4_i64,
      )
    end
  end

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

  it "places === on the left-associative equality tier between additive and relational operators" do
    cases = {
      {"a === b === c", "===", "===", true},
      {"a === b == c", "==", "===", true},
      {"a == b === c", "===", "==", true},
      {"a != b === c", "===", "!=", true},
      {"a === b != c", "!=", "===", true},
      {"a < b === c", "<", "===", false},
      {"a + b === c", "===", "+", true},
    }

    cases.each do |source, outer_name, inner_name, inner_on_left|
      result = binary_operator_tier_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source}: #{result.issue.try(&.message)}"

      tree = result.tree.not_nil!
      outer = tree.resolve(result.root.not_nil!)
      outer.call_form.should eq(AdamasV2::CallForm::Operator), source
      outer.name.should eq(outer_name), source
      binary_operator_tier_text(result, outer.name_span.not_nil!).should eq(outer_name), source

      inner = tree.resolve(outer.children[inner_on_left ? 0 : 1])
      inner.call_form.should eq(AdamasV2::CallForm::Operator), source
      inner.name.should eq(inner_name), source
      binary_operator_tier_text(result, inner.name_span.not_nil!).should eq(inner_name), source
    end
  end

  it "composes === in a free function body" do
    source = "def compare(left : Int32, right : Int32) : Bool\n  left === right\nend\n"
    result = binary_operator_tier_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    call = binary_operator_tier_function_expression(result)
    call.call_form.should eq(AdamasV2::CallForm::Operator)
    call.name.should eq("===")
    binary_operator_tier_text(result, call.name_span.not_nil!).should eq("===")
    tree = result.tree.not_nil!
    tree.resolve(call.children.first).name.should eq("left")
    tree.resolve(call.children.last).name.should eq("right")
  end

  it "requires the exact executable === token and its source corridor" do
    forged_sources = {
      {"# 1 === 2\n", 2_i64, 4_i64, 7_i64, 8_i64},
      {"\"1 === 2\"", 1_i64, 3_i64, 6_i64, 7_i64},
      {"1 ==== 2", 0_i64, 2_i64, 5_i64, 7_i64},
      {"1\n=== 2", 0_i64, 2_i64, 5_i64, 6_i64},
    }
    forged_sources.each do |source, left_start, operator_start, operator_end, right_start|
      expect_raises(ArgumentError) do
        binary_operator_tier_rebased_operator_tree(
          "1 == 2",
          "===",
          source,
          left_start,
          operator_start,
          operator_end,
          right_start,
        )
      end
    end

    expect_raises(ArgumentError) do
      binary_operator_tier_rebased_operator_tree(
        "1 == 2",
        "===",
        "1 == 2",
        0_i64,
        2_i64,
        4_i64,
        5_i64,
      )
    end
  end

  it "rejects a missing === operand without publishing a tree" do
    result = binary_operator_tier_parse("1 ===")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    result.tree.should be_nil
  end

  it "keeps === outside native scalar lowering" do
    result = binary_operator_tier_parse("1 === 2\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    expression = tree.resolve(tree.root.not_nil!)
    expression.name.should eq("===")

    lowered = AdamasV2::ScalarLowerer.new(result.revision).lower(tree)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    lowered.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "admits comparison continuation while preserving malformed operand classifications" do
    scalar_newline = binary_operator_tier_parse("1 <\n 2")
    scalar_newline.status.should eq(AdamasV2::ParseStatus::Complete), scalar_newline.issue.try(&.message)
    scalar_call = scalar_newline.tree.not_nil!.resolve(scalar_newline.root.not_nil!)
    scalar_call.name.should eq("<")
    scalar_newline.tree.not_nil!.resolve(scalar_call.children.first).value.should eq("1")
    scalar_newline.tree.not_nil!.resolve(scalar_call.children.last).value.should eq("2")

    nominal_newline = binary_operator_tier_parse("class Compare\n  def value\n    1 <\n      2\n  end\nend\n")
    nominal_newline.status.should eq(AdamasV2::ParseStatus::Complete), nominal_newline.issue.try(&.message)
    nominal_call = binary_operator_tier_method_expression(nominal_newline)
    nominal_call.name.should eq("<")
    nominal_newline.tree.not_nil!.resolve(nominal_call.children.first).value.should eq("1")
    nominal_newline.tree.not_nil!.resolve(nominal_call.children.last).value.should eq("2")

    leading_newline = binary_operator_tier_parse("class Compare\n  def value(left : Int32, right : Int32) : Bool\n    left\n    == right\n  end\nend\n")
    leading_newline.status.should eq(AdamasV2::ParseStatus::Unsupported)
    leading_newline.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    leading_newline.tree.should be_nil

    scalar_repeated = binary_operator_tier_parse("1 < == 2")
    scalar_repeated.status.should eq(AdamasV2::ParseStatus::Rejected)
    scalar_repeated.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)

    nominal_repeated = binary_operator_tier_parse("class Compare\n  def value\n    1 < == 2\n  end\nend\n")
    nominal_repeated.status.should eq(AdamasV2::ParseStatus::Rejected)
    nominal_repeated.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    scalar_repeated.issue.not_nil!.message.should eq(nominal_repeated.issue.not_nil!.message)

    doubled_equality = binary_operator_tier_parse("class Compare\n  def value(left : Int32, right : Int32) : Bool\n    left == == right\n  end\nend\n")
    doubled_equality.status.should eq(AdamasV2::ParseStatus::Rejected)
    doubled_equality.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    doubled_equality.tree.should be_nil

    equality_semicolon = binary_operator_tier_parse("class Compare\n  def value(left : Int32, right : Int32) : Bool\n    left ==; right\n  end\nend\n")
    equality_semicolon.status.should eq(AdamasV2::ParseStatus::Rejected)
    equality_semicolon.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    equality_semicolon.tree.should be_nil

    scalar_eof = binary_operator_tier_parse("1 <")
    scalar_eof.status.should eq(AdamasV2::ParseStatus::Rejected)
    scalar_eof.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    scalar_eof.issue.not_nil!.message.should eq("expected an expression after <")

    nominal_eof = binary_operator_tier_parse("class Compare\n  def value\n    1 <")
    nominal_eof.status.should eq(AdamasV2::ParseStatus::Rejected)
    nominal_eof.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    nominal_eof.issue.not_nil!.message.should eq("expected an expression after <")

    bitwise_repeated = binary_operator_tier_parse("1 | ^ 2")
    bitwise_repeated.status.should eq(AdamasV2::ParseStatus::Rejected)
    bitwise_repeated.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    bitwise_eof = binary_operator_tier_parse("1 >>")
    bitwise_eof.status.should eq(AdamasV2::ParseStatus::Rejected)
    bitwise_eof.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    bitwise_eof.issue.not_nil!.message.should eq("expected an expression after >>")
  end

  it "places bitwise OR below AND and records source-owned operator spans" do
    source = "class Bits\n  def value\n    a | b & c\n  end\nend\n"
    result = binary_operator_tier_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = binary_operator_tier_method_expression(result)
    outer.name.should eq("|")
    outer.call_form.should eq(AdamasV2::CallForm::Operator)
    binary_operator_tier_text(result, outer.name_span.not_nil!).should eq("|")
    binary_operator_tier_text(result, outer.span).should eq("a | b & c")
    left = tree.resolve(outer.children.first)
    left.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    left.name.should eq("a")
    inner = tree.resolve(outer.children.last)
    inner.name.should eq("&")
    binary_operator_tier_text(result, inner.name_span.not_nil!).should eq("&")
    tree.resolve(inner.children.first).name.should eq("b")
    tree.resolve(inner.children.last).name.should eq("c")
  end

  it "places XOR and OR on the same left-associative tier" do
    source = "class Bits\n  def value\n    a ^ b | c\n  end\nend\n"
    result = binary_operator_tier_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = binary_operator_tier_method_expression(result)
    outer.name.should eq("|")
    binary_operator_tier_text(result, outer.name_span.not_nil!).should eq("|")
    inner = tree.resolve(outer.children.first)
    inner.name.should eq("^")
    binary_operator_tier_text(result, inner.name_span.not_nil!).should eq("^")
    tree.resolve(inner.children.first).name.should eq("a")
    tree.resolve(inner.children.last).name.should eq("b")
    tree.resolve(outer.children.last).name.should eq("c")

    reverse_source = "class Bits\n  def value\n    a | b ^ c\n  end\nend\n"
    reverse = binary_operator_tier_parse(reverse_source)
    reverse.status.should eq(AdamasV2::ParseStatus::Complete), reverse.issue.try(&.message)
    reverse_tree = reverse.tree.not_nil!
    reverse_outer = binary_operator_tier_method_expression(reverse)
    reverse_outer.name.should eq("^")
    reverse_inner = reverse_tree.resolve(reverse_outer.children.first)
    reverse_inner.name.should eq("|")
    binary_operator_tier_text(reverse, reverse_inner.name_span.not_nil!).should eq("|")
    reverse_tree.resolve(reverse_inner.children.first).name.should eq("a")
    reverse_tree.resolve(reverse_inner.children.last).name.should eq("b")
    reverse_tree.resolve(reverse_outer.children.last).name.should eq("c")
  end

  it "keeps comparison tiers below bitwise operators" do
    equality = binary_operator_tier_parse("class Bits\n  def value\n    a == b | c\n  end\nend\n")
    equality.status.should eq(AdamasV2::ParseStatus::Complete), equality.issue.try(&.message)
    equality_tree = equality.tree.not_nil!
    equality_outer = binary_operator_tier_method_expression(equality)
    equality_outer.name.should eq("==")
    equality_right = equality_tree.resolve(equality_outer.children.last)
    equality_right.name.should eq("|")
    binary_operator_tier_text(equality, equality_right.name_span.not_nil!).should eq("|")

    relational = binary_operator_tier_parse("class Bits\n  def value\n    a < b ^ c\n  end\nend\n")
    relational.status.should eq(AdamasV2::ParseStatus::Complete), relational.issue.try(&.message)
    relational_tree = relational.tree.not_nil!
    relational_outer = binary_operator_tier_method_expression(relational)
    relational_outer.name.should eq("<")
    relational_right = relational_tree.resolve(relational_outer.children.last)
    relational_right.name.should eq("^")
    binary_operator_tier_text(relational, relational_right.name_span.not_nil!).should eq("^")
  end

  it "places shifts above bitwise AND and keeps both shifts left-associative" do
    source = "class Bits\n  def value\n    a & b << c >> d + e\n  end\nend\n"
    result = binary_operator_tier_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = binary_operator_tier_method_expression(result)
    outer.name.should eq("&")
    and_right = tree.resolve(outer.children.last)
    and_right.name.should eq(">>")
    binary_operator_tier_text(result, and_right.name_span.not_nil!).should eq(">>")
    shift_left = tree.resolve(and_right.children.first)
    shift_left.name.should eq("<<")
    tree.resolve(shift_left.children.first).name.should eq("b")
    shift_add = tree.resolve(and_right.children.last)
    shift_add.name.should eq("+")
    tree.resolve(shift_add.children.first).name.should eq("d")
    tree.resolve(shift_add.children.last).name.should eq("e")
  end

  it "authenticates newline and comment trivia after an operator" do
    source = "class Bits\n  def value\n    a &\n      # continuation\n      b\n  end\nend\n"
    result = binary_operator_tier_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = binary_operator_tier_method_expression(result)
    outer.name.should eq("&")
    binary_operator_tier_text(result, outer.name_span.not_nil!).should eq("&")
    tree.resolve(outer.children.first).name.should eq("a")
    tree.resolve(outer.children.last).name.should eq("b")
    binary_operator_tier_text(result, outer.span).should eq("a &\n      # continuation\n      b")
  end

  it "keeps operator-named receiver calls in the existing receiver grammar" do
    {
      {"|", "left.|(right)"},
      {">>", "left.>>(right)"},
    }.each do |name, expression|
      source = "class Bits\n  def value\n    #{expression}\n  end\nend\n"
      result = binary_operator_tier_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      call = binary_operator_tier_method_expression(result)
      call.name.should eq(name)
      call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
      binary_operator_tier_text(result, call.name_span.not_nil!).should eq(name)
      tree.resolve(call.children.first).name.should eq("left")
      tree.resolve(call.children.last).name.should eq("right")
      binary_operator_tier_text(result, call.span).should eq(expression)
    end
  end

  it "places wrapping addition on the additive tier and preserves its exact source span" do
    cases = {
      {"1 &+ 2 + 3", "+", "&+", "3"},
      {"1 + 2 &+ 3", "&+", "+", "3"},
      {"1 &+ 2 &+ 3", "&+", "&+", "3"},
    }
    cases.each do |source, outer_name, left_name, right_value|
      result = binary_operator_tier_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      outer = tree.resolve(result.root.not_nil!)
      outer.name.should eq(outer_name)
      outer.call_form.should eq(AdamasV2::CallForm::Operator)
      binary_operator_tier_text(result, outer.name_span.not_nil!).should eq(outer_name)
      left = tree.resolve(outer.children.first)
      left.name.should eq(left_name)
      tree.resolve(outer.children.last).value.should eq(right_value)
    end

    product_source = "1 &+ 2 * 3"
    product = binary_operator_tier_parse(product_source)
    product.status.should eq(AdamasV2::ParseStatus::Complete), product.issue.try(&.message)
    product_tree = product.tree.not_nil!
    product_root = product_tree.resolve(product.root.not_nil!)
    product_root.name.should eq("&+")
    product_tree.resolve(product_root.children.last).name.should eq("*")

    {"1 &+ +2", "1&++2"}.each do |source|
      adjacent_unary = binary_operator_tier_parse(source)
      adjacent_unary.status.should eq(AdamasV2::ParseStatus::Complete), adjacent_unary.issue.try(&.message)
      adjacent_tree = adjacent_unary.tree.not_nil!
      adjacent_root = adjacent_tree.resolve(adjacent_unary.root.not_nil!)
      adjacent_root.name.should eq("&+")
      binary_operator_tier_text(adjacent_unary, adjacent_tree.resolve(adjacent_root.children.last).span).should eq("+2")
    end

    spaced_bitwise = binary_operator_tier_parse("1 & +2")
    spaced_bitwise.status.should eq(AdamasV2::ParseStatus::Complete), spaced_bitwise.issue.try(&.message)
    spaced_tree = spaced_bitwise.tree.not_nil!
    spaced_root = spaced_tree.resolve(spaced_bitwise.root.not_nil!)
    spaced_root.name.should eq("&")
    binary_operator_tier_text(spaced_bitwise, spaced_tree.resolve(spaced_root.children.last).span).should eq("+2")

    method_source = "class Counter\n  def add(delta : Int32)\n    @value &+ delta\n  end\nend\n"
    method_result = binary_operator_tier_parse(method_source)
    method_result.status.should eq(AdamasV2::ParseStatus::Complete), method_result.issue.try(&.message)
    method_tree = method_result.tree.not_nil!
    method_call = binary_operator_tier_method_expression(method_result)
    method_call.name.should eq("&+")
    method_call.call_form.should eq(AdamasV2::CallForm::Operator)
    binary_operator_tier_text(method_result, method_call.name_span.not_nil!).should eq("&+")
    method_tree.resolve(method_call.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    method_tree.resolve(method_call.children.last).name.should eq("delta")

    newline = binary_operator_tier_parse("class Counter\n  def add\n    1 &+\n      2\n  end\nend\n")
    newline.status.should eq(AdamasV2::ParseStatus::Complete), newline.issue.try(&.message)
    newline_call = binary_operator_tier_method_expression(newline)
    newline_call.name.should eq("&+")
    binary_operator_tier_text(newline, newline_call.span).should eq("1 &+\n      2")

    comment_newline = binary_operator_tier_parse("class Counter\n  def add\n    1 &+ # continuation\n      2\n  end\nend\n")
    comment_newline.status.should eq(AdamasV2::ParseStatus::Complete), comment_newline.issue.try(&.message)
    comment_call = binary_operator_tier_method_expression(comment_newline)
    comment_call.name.should eq("&+")
    binary_operator_tier_text(comment_newline, comment_call.span).should eq("1 &+ # continuation\n      2")

    malformed = binary_operator_tier_parse("1 &+* 2")
    malformed.status.should eq(AdamasV2::ParseStatus::Unsupported)
    malformed.tree.should be_nil
  end

  it "places wrapping subtraction on the shared additive tier and preserves source spans" do
    cases = {
      {"1 &- 2 + 3", "+", "&-", "3"},
      {"1 + 2 &- 3", "&-", "+", "3"},
      {"1 &- 2 &- 3", "&-", "&-", "3"},
    }
    cases.each do |source, outer_name, left_name, right_value|
      result = binary_operator_tier_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      outer = tree.resolve(result.root.not_nil!)
      outer.name.should eq(outer_name)
      outer.call_form.should eq(AdamasV2::CallForm::Operator)
      binary_operator_tier_text(result, outer.name_span.not_nil!).should eq(outer_name)
      left = tree.resolve(outer.children.first)
      left.name.should eq(left_name)
      tree.resolve(outer.children.last).value.should eq(right_value)
    end

    product = binary_operator_tier_parse("1 &- 2 * 3")
    product.status.should eq(AdamasV2::ParseStatus::Complete), product.issue.try(&.message)
    product_tree = product.tree.not_nil!
    product_root = product_tree.resolve(product.root.not_nil!)
    product_root.name.should eq("&-")
    product_tree.resolve(product_root.children.last).name.should eq("*")

    {"1 &-2", "1 &+2"}.each do |source|
      adjacent = binary_operator_tier_parse(source)
      adjacent.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{adjacent.issue.try(&.message)}"
      adjacent_root = adjacent.tree.not_nil!.resolve(adjacent.root.not_nil!)
      adjacent_root.name.should eq(source.includes?("&-") ? "&-" : "&+")
    end
  end

  it "admits prefix wrapping subtraction and operator continuation trivia consistently" do
    {"&-1", "&- 1", "&-\n  1"}.each do |source|
      result = begin
        binary_operator_tier_parse(source)
      rescue error : ArgumentError
        raise ArgumentError.new("#{source.inspect}: #{error.message}")
      end
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{result.issue.try(&.message)}"
      root = result.tree.not_nil!.resolve(result.root.not_nil!)
      root.name.should eq("&-")
      root.call_form.should eq(AdamasV2::CallForm::Operator)
      root.children.size.should eq(1)
    end

    {"+", "-", "&+", "&-"}.each do |operator|
      ["1 #{operator}\n  2", "1 #{operator} # continuation\n  2"].each do |source|
        result = binary_operator_tier_parse(source)
        result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{result.issue.try(&.message)}"
        root = result.tree.not_nil!.resolve(result.root.not_nil!)
        root.name.should eq(operator)
      end

      separated = binary_operator_tier_parse("1 #{operator}; 2")
      separated.status.complete?.should be_false, operator
      separated.tree.should be_nil
    end
  end

  it "requires wrapping-minus operators to be exact executable code tokens" do
    {
      {"\"1 &- 2\"", 1_i64, 3_i64, 5_i64, 6_i64},
      {"# 1 &- 2\n", 2_i64, 4_i64, 6_i64, 7_i64},
    }.each do |source, left_start, operator_start, operator_end, right_start|
      expect_raises(ArgumentError) do
        binary_operator_tier_rebased_operator_tree(
          "1 &- 2",
          "&-",
          source, left_start, operator_start, operator_end, right_start
        )
      end
    end

    {
      {"1 &-= 2", 2_i64, 4_i64, 6_i64},
      {"1 &-> 2", 2_i64, 4_i64, 6_i64},
      {"1 &&- 2", 3_i64, 5_i64, 6_i64},
    }.each do |source, operator_start, operator_end, right_start|
      expect_raises(ArgumentError) do
        binary_operator_tier_rebased_operator_tree(
          "1 &- 2",
          "&-",
          source, 0_i64, operator_start, operator_end, right_start
        )
      end
    end
  end

  it "places wrapping multiplication on the multiplicative tier and preserves source spans" do
    cases = {
      {"1 &* 2 * 3", "*", "&*", "3"},
      {"1 * 2 &* 3", "&*", "*", "3"},
      {"1 &* 2 &* 3", "&*", "&*", "3"},
      {"1 // 2 &* 3", "&*", "//", "3"},
      {"1 &* 2 + 3", "+", "&*", "3"},
      {"1 &* 2 &- 3", "&-", "&*", "3"},
    }
    cases.each do |source, outer_name, left_name, right_value|
      result = binary_operator_tier_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      outer = tree.resolve(result.root.not_nil!)
      outer.name.should eq(outer_name)
      outer.call_form.should eq(AdamasV2::CallForm::Operator)
      binary_operator_tier_text(result, outer.name_span.not_nil!).should eq(outer_name)
      tree.resolve(outer.children.first).name.should eq(left_name)
      tree.resolve(outer.children.last).value.should eq(right_value)
    end

    {"1 + 2 &* 3", "1 &+ 2 &* 3", "1 &- 2 &* 3"}.each do |source|
      result = binary_operator_tier_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      tree.resolve(tree.resolve(result.root.not_nil!).children.last).name.should eq("&*")
    end

    {"1 &*2", "1&*2", "1 &*\n  2", "1 &* # continuation\n  2"}.each do |source|
      result = binary_operator_tier_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{result.issue.try(&.message)}"
      root = result.tree.not_nil!.resolve(result.root.not_nil!)
      root.name.should eq("&*")
      binary_operator_tier_text(result, root.name_span.not_nil!).should eq("&*")
    end
  end

  # Crystal reads the plain star of `foo *a` as a splat, but never the star of `&*`.
  it "reads wrapping multiplication after a bare name as a binary operator" do
    {"foo &*a", "foo &* a"}.each do |source|
      result = binary_operator_tier_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{result.issue.try(&.message)}"
      root = result.tree.not_nil!.resolve(result.root.not_nil!)
      root.name.should eq("&*")
      root.call_form.should eq(AdamasV2::CallForm::Operator)
      root.children.size.should eq(2)
    end
  end

  it "refuses wrapping multiplication without two operands and its neighboring spellings" do
    ["&* 2", "1 &*", "1 &* ; 2", "1 &* * 2", "1 &** 2", "1 &&* 2", "1 & * 2", "1\n&* 2"].each do |source|
      result = binary_operator_tier_parse(source)
      result.status.complete?.should be_false, source
      result.tree.should be_nil
    end
  end

  it "requires wrapping-star operators to be exact executable code tokens" do
    {
      {"\"1 &* 2\"", 1_i64, 3_i64, 5_i64, 6_i64},
      {"# 1 &* 2\n", 2_i64, 4_i64, 6_i64, 7_i64},
      {"1 &*= 2", 0_i64, 2_i64, 4_i64, 6_i64},
      {"1 &** 2", 0_i64, 2_i64, 4_i64, 6_i64},
      {"1 &&* 2", 0_i64, 3_i64, 5_i64, 6_i64},
    }.each do |source, left_start, operator_start, operator_end, right_start|
      expect_raises(ArgumentError) do
        binary_operator_tier_rebased_operator_tree(
          "1 &* 2",
          "&*",
          source, left_start, operator_start, operator_end, right_start
        )
      end
    end
  end

  it "authenticates a rebased multiplication continuation after its operator" do
    tree = binary_operator_tier_rebased_operator_tree(
      "1 * 2",
      "*",
      "1 *\n2",
      0_i64,
      2_i64,
      3_i64,
      4_i64,
    )
    root = tree.resolve(tree.root)
    root.call_form.should eq(AdamasV2::CallForm::Operator)
    root.name.should eq("*")
    root.span.start_byte.should eq(0_i64)
    root.span.end_byte.should eq(5_i64)
    root.name_span.not_nil!.start_byte.should eq(2_i64)
    root.name_span.not_nil!.end_byte.should eq(3_i64)
    left, right = root.children.map { |ref| tree.resolve(ref) }
    left.value.should eq("1")
    left.span.start_byte.should eq(0_i64)
    left.span.end_byte.should eq(1_i64)
    right.value.should eq("2")
    right.span.start_byte.should eq(4_i64)
    right.span.end_byte.should eq(5_i64)
  end
end
