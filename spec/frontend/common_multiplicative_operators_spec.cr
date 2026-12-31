require "../spec_helper"

private def common_multiplicative_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-multiplicative-operators-spec", "mem://common-multiplicative-operators-spec", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_multiplicative_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_multiplicative_assert_unterminated_regex!(result : AdamasV2::ParseResult, slash_start : Int64)
  result.status.should eq(AdamasV2::ParseStatus::Rejected)
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::LexicalError)
  issue.range.should be_a(AdamasV2::RawByteRange)
  range = issue.range.as(AdamasV2::RawByteRange)
  range.validate_for!(result.revision)
  range.start_byte.should eq(slash_start)
  range.end_byte.should eq(slash_start + 1_i64)
end

private def common_multiplicative_operator_call(
  result : AdamasV2::ParseResult,
  operator : String,
  expression : String,
) : AdamasV2::SyntaxNode
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  matches = tree.nodes.select do |node|
    node.kind.call? && node.call_form.try(&.operator?) == true && node.name == operator &&
      common_multiplicative_text(result, node.span) == expression
  end
  matches.size.should eq(1), "expected one #{operator.inspect} operator Call for #{expression.inspect}"
  call = matches.first
  call.children.size.should eq(2)
  call.name_span.should_not be_nil
  common_multiplicative_text(result, call.name_span.not_nil!).should eq(operator)
  call
end

private def common_multiplicative_assert_binary!(
  result : AdamasV2::ParseResult,
  operator : String,
  expression : String,
  left_source : String,
  right_source : String,
) : AdamasV2::SyntaxNode
  call = common_multiplicative_operator_call(result, operator, expression)
  tree = result.tree.not_nil!
  left = tree.resolve(call.children.first)
  right = tree.resolve(call.children.last)
  common_multiplicative_text(result, left.span).should eq(left_source)
  common_multiplicative_text(result, right.span).should eq(right_source)
  left.span.end_byte.should be <= call.name_span.not_nil!.start_byte
  call.name_span.not_nil!.end_byte.should be <= right.span.start_byte
  call
end

private def common_multiplicative_forged_tree(
  operator : String,
  source : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-multiplicative-forgery", "mem://common-multiplicative-forgery", "root"),
    source.to_slice,
  )
  left_start = source.index("left").not_nil!.to_i64
  operator_start = source.index(operator).not_nil!.to_i64
  operator_end = operator_start + operator.bytesize.to_i64
  right_start = source.index("right", operator_end.to_i).not_nil!.to_i64
  right_end = right_start + "right".bytesize.to_i64
  arena = AdamasV2::ArenaId.create(revision, "common-multiplicative-forgery")
  left_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  right_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  root_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  left = AdamasV2::SyntaxNode.new(
    left_ref,
    AdamasV2::SyntaxNodeKind::Var,
    AdamasV2::SourceSpan.new(revision, left_start, left_start + "left".bytesize.to_i64),
    "left",
    nil,
    [] of AdamasV2::NodeRef,
  )
  right = AdamasV2::SyntaxNode.new(
    right_ref,
    AdamasV2::SyntaxNodeKind::Var,
    AdamasV2::SourceSpan.new(revision, right_start, right_end),
    "right",
    nil,
    [] of AdamasV2::NodeRef,
  )
  root = AdamasV2::SyntaxNode.new(
    root_ref,
    AdamasV2::SyntaxNodeKind::Call,
    AdamasV2::SourceSpan.new(revision, left_start, right_end),
    operator,
    nil,
    [left_ref, right_ref],
    call_form: AdamasV2::CallForm::Operator,
    name_span: AdamasV2::SourceSpan.new(revision, operator_start, operator_end),
  )
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, [left, right, root])
end

private def common_multiplicative_forged_regex_array_tree(
  source : String,
  array_start : Int64,
  array_end : Int64,
  left_start : Int64,
  left_end : Int64,
  right_start : Int64,
  right_end : Int64,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-multiplicative-regex-array-forgery", "mem://common-multiplicative-regex-array-forgery", "root"),
    source.to_slice,
  )
  arena = AdamasV2::ArenaId.create(revision, "common-multiplicative-regex-array-forgery")
  left_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  right_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  root_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  left = AdamasV2::SyntaxNode.new(
    left_ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    AdamasV2::SourceSpan.new(revision, left_start, left_end),
    nil,
    "1",
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal),
  )
  right = AdamasV2::SyntaxNode.new(
    right_ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    AdamasV2::SourceSpan.new(revision, right_start, right_end),
    nil,
    "2",
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal),
  )
  array = AdamasV2::SyntaxNode.new(
    root_ref,
    AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral,
    AdamasV2::SourceSpan.new(revision, array_start, array_end),
    nil,
    nil,
    [left_ref, right_ref],
  )
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, [left, right, array])
end

describe "common multiplicative operators" do
  it "left-folds *, //, /, and % at one exact source-owned tier" do
    source = "1 * 2 // 3 / 4 % 5"
    result = common_multiplicative_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    current = tree.resolve(result.root.not_nil!)

    { {"%", "5"}, {"/", "4"}, {"//", "3"}, {"*", "2"} }.each do |operator, right_value|
      current.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      current.call_form.should eq(AdamasV2::CallForm::Operator)
      current.name.should eq(operator)
      current.children.size.should eq(2)
      common_multiplicative_text(result, current.name_span.not_nil!).should eq(operator)
      common_multiplicative_text(result, current.span).should eq(common_multiplicative_text(
        result,
        AdamasV2::SourceSpan.new(result.revision, 0_i64, current.span.end_byte),
      ))
      right = tree.resolve(current.children.last)
      right.value.should eq(right_value)
      current = tree.resolve(current.children.first)
      current.kind.should eq(AdamasV2::SyntaxNodeKind::Call) if operator != "*"
    end

    current.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    current.value.should eq("1")
    {"*", "//", "/", "%"}.each do |operator|
      tree.nodes.count { |node| node.kind.call? && node.call_form.try(&.operator?) == true && node.name == operator }.should eq(1)
    end

    adjacent_modulo = common_multiplicative_parse("8%2")
    common_multiplicative_assert_binary!(adjacent_modulo, "%", "8%2", "8", "2")

    {
      {"*", "1 * 2", "1", "2"},
      {"//", "1 * 2 // 3", "1 * 2", "3"},
      {"/", "1 * 2 // 3 / 4", "1 * 2 // 3", "4"},
      {"%", source, "1 * 2 // 3 / 4", "5"},
    }.each do |operator, expression, left_source, right_source|
      common_multiplicative_assert_binary!(result, operator, expression, left_source, right_source)
    end
  end

  it "keeps the shared product tier tighter than addition and comparison, with unary operands intact" do
    product_on_additive_rhs = common_multiplicative_parse("1 + 2 / 3 * 4 % 5 // 6")
    product_on_additive_rhs.status.should eq(AdamasV2::ParseStatus::Complete), product_on_additive_rhs.issue.try(&.message)
    additive_tree = product_on_additive_rhs.tree.not_nil!
    additive = additive_tree.resolve(product_on_additive_rhs.root.not_nil!)
    additive.name.should eq("+")
    product = additive_tree.resolve(additive.children.last)
    product.name.should eq("//")
    product.call_form.should eq(AdamasV2::CallForm::Operator)

    additive_on_product_rhs = common_multiplicative_parse("8 / 2 + 3")
    additive_on_product_rhs.status.should eq(AdamasV2::ParseStatus::Complete), additive_on_product_rhs.issue.try(&.message)
    additive_root = additive_on_product_rhs.tree.not_nil!.resolve(additive_on_product_rhs.root.not_nil!)
    additive_root.name.should eq("+")
    additive_on_product_rhs.tree.not_nil!.resolve(additive_root.children.first).name.should eq("/")

    relational_rhs = common_multiplicative_parse("1 < 2 / 3")
    relational_rhs.status.should eq(AdamasV2::ParseStatus::Complete), relational_rhs.issue.try(&.message)
    relational_tree = relational_rhs.tree.not_nil!
    relational = relational_tree.resolve(relational_rhs.root.not_nil!)
    relational.name.should eq("<")
    relational_tree.resolve(relational.children.last).name.should eq("/")

    relational_lhs = common_multiplicative_parse("1 / 2 < 3")
    relational_lhs.status.should eq(AdamasV2::ParseStatus::Complete), relational_lhs.issue.try(&.message)
    relational_lhs_tree = relational_lhs.tree.not_nil!
    relational_lhs_root = relational_lhs_tree.resolve(relational_lhs.root.not_nil!)
    relational_lhs_root.name.should eq("<")
    relational_lhs_tree.resolve(relational_lhs_root.children.first).name.should eq("/")

    unary = common_multiplicative_parse("-(8) / +(2) % 3")
    unary.status.should eq(AdamasV2::ParseStatus::Complete), unary.issue.try(&.message)
    unary_tree = unary.tree.not_nil!
    modulo = unary_tree.resolve(unary.root.not_nil!)
    modulo.name.should eq("%")
    division = unary_tree.resolve(modulo.children.first)
    division.name.should eq("/")
    unary_tree.resolve(division.children.first).name.should eq("-")
    unary_tree.resolve(division.children.last).name.should eq("+")
  end

  it "uses the same operator Call shape in root, function, nominal, block, Proc, default, and aggregate expressions" do
    cases = [
      {"root", "8 / 2", "/", "8 / 2", "8", "2"},
      {"function", "def quotient(value : Int32)\n  value % 2\nend\n", "%", "value % 2", "value", "2"},
      {"nominal slash", "class Quotient\n  def value(input : Int32)\n    input / 2\n  end\nend\n", "/", "input / 2", "input", "2"},
      {"nominal modulo", "class Quotient\n  def value(input : Int32)\n    input % 3\n  end\nend\n", "%", "input % 3", "input", "3"},
      {"block slash", "values.map { |item| item / 2 }", "/", "item / 2", "item", "2"},
      {"block modulo", "values.map { |item| item % 2 }", "%", "item % 2", "item", "2"},
      {"existing multiplication", "values.map { |item| item * 2 }", "*", "item * 2", "item", "2"},
      {"existing floor division", "def floor(value : Int32)\n  value // 2\nend\n", "//", "value // 2", "value", "2"},
      {"Proc", "->(item : Int32) { item / 2 }", "/", "item / 2", "item", "2"},
      {"default", "def quotient(value = 8 % 2)\n  value\nend\n", "%", "8 % 2", "8", "2"},
    ]

    cases.each do |label, source, operator, expression, left_source, right_source|
      result = common_multiplicative_parse(source)
      call = common_multiplicative_assert_binary!(result, operator, expression, left_source, right_source)
      call.name.should eq(operator), label
      call.call_form.should eq(AdamasV2::CallForm::Operator), label
    end

    aggregate_source = "[8 / 2, 9 % 4]"
    aggregate = common_multiplicative_parse(aggregate_source)
    common_multiplicative_assert_binary!(aggregate, "/", "8 / 2", "8", "2")
    common_multiplicative_assert_binary!(aggregate, "%", "9 % 4", "9", "4")

    bound_local_aggregate = common_multiplicative_parse("a = 1\n[a /[2, 3]]")
    common_multiplicative_assert_binary!(bound_local_aggregate, "/", "a /[2, 3]", "a", "[2, 3]")
  end

  it "continues after every product operator and rejects an operator starting the next line" do
    { {"8 *\n  2", "*"}, {"8 //\n  2", "//"}, {"8 /\n  2", "/"}, {"8 %\n  2", "%"} }.each do |source, operator|
      result = common_multiplicative_parse(source)
      common_multiplicative_assert_binary!(result, operator, source, "8", "2")
    end

    leading_regex = common_multiplicative_parse("8\n/ 2")
    common_multiplicative_assert_unterminated_regex!(leading_regex, 2_i64)

    {"*", "//", "%"}.each do |operator|
      leading_operator = common_multiplicative_parse("8\n#{operator} 2")
      leading_operator.status.should eq(AdamasV2::ParseStatus::Unsupported), operator
      leading_operator.tree.should be_nil, operator
      leading_operator.root.should be_nil, operator
    end

    { {"8 * # trailing comment\n  2", "*"}, {"8 // # trailing comment\n  2", "//"}, {"8 / # trailing comment\n  2", "/"}, {"8 % # trailing comment\n  2", "%"} }.each do |source, operator|
      result = common_multiplicative_parse(source)
      common_multiplicative_assert_binary!(result, operator, source, "8", "2")
    end

    { {"8 * # trailing comment\r\n  2", "*"}, {"8 // # trailing comment\r\n  2", "//"}, {"8 / # trailing comment\r\n  2", "/"}, {"8 % # trailing comment\r\n  2", "%"} }.each do |source, operator|
      result = common_multiplicative_parse(source)
      common_multiplicative_assert_binary!(result, operator, source, "8", "2")
    end
  end

  it "left-folds division across array RHS expressions and continuation after the second slash" do
    {
      {"bound local, same line", "a = 8\na /[1, 2]/ 3", "a /[1, 2]/ 3", "a /[1, 2]", "a"},
      {"bound local, continued RHS", "a = 8\na /[1, 2]/\n  3", "a /[1, 2]/\n  3", "a /[1, 2]", "a"},
      {"numeric, same line", "8 / [1, 2] / 3", "8 / [1, 2] / 3", "8 / [1, 2]", "8"},
      {"numeric, continued RHS", "8 / [1, 2] /\n  3", "8 / [1, 2] /\n  3", "8 / [1, 2]", "8"},
    }.each do |label, source, outer_expression, inner_expression, left_source|
      result = common_multiplicative_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      inner = common_multiplicative_assert_binary!(
        result,
        "/",
        inner_expression,
        left_source,
        "[1, 2]",
      )
      outer = common_multiplicative_assert_binary!(
        result,
        "/",
        outer_expression,
        inner_expression,
        "3",
      )
      outer.children.first.should eq(inner.ref), label
      result.tree.not_nil!.resolve(inner.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral), label
    end
  end

  it "admits measured regex atoms at expression and command-argument starts" do
    {
      {"root regex", "/pattern/", "/pattern/"},
      {"bare command regex argument", "consume /pattern/", "/pattern/"},
      {"unbound command regex argument", "foo /bar/", "/bar/"},
      {"receiver command regex argument", "account.amount /bar/", "/bar/"},
      {"unbound command regex with brackets", "foo /[1, 2]/", "/[1, 2]/"},
      {"percent regex argument", "consume %r{pattern}", "%r{pattern}"},
    }.each do |label, source, literal_source|
      result = common_multiplicative_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      regexes = tree.nodes.select { |node| node.kind.to_s == "RegexLiteral" }
      regexes.size.should eq(1), label
      common_multiplicative_text(result, regexes.first.span).should eq(literal_source), label
    end
  end

  it "resolves unsupported slash and percent literal roles without publishing a partial tree" do
    {
      {"percent string array", "%w(words)"},
      {"percent string literal", "%(words)"},
      {"percent symbol array", "%i[words]"},
      {"percent interpolated string array", "%W<words>"},
      {"percent command literal", "%x{echo words}"},
      {"percent delimited string", "%q|words|"},
      {"percent slash-delimited string", "%/words/"},
      {"percent literal after a command", "foo %w(words)"},
      {"bound local percent literal", "a = 1\na %w(words)"},
    }.each do |label, source|
      result = common_multiplicative_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
    end

    {
      {"unclosed unbound slash regex argument", "foo /bar", 4_i64},
      {"unclosed receiver command regex argument", "account.amount /bar", 15_i64},
    }.each do |label, source, slash_start|
      result = common_multiplicative_parse(source)
      common_multiplicative_assert_unterminated_regex!(result, slash_start)
    end

    bound_local = common_multiplicative_parse("def quotient(value : Int32)\n  value / 2\nend\n")
    common_multiplicative_assert_binary!(bound_local, "/", "value / 2", "value", "2")
    explicit_gap = common_multiplicative_parse("foo / bar")
    common_multiplicative_assert_binary!(explicit_gap, "/", "foo / bar", "foo", "bar")
    adjacent = common_multiplicative_parse("foo/bar")
    common_multiplicative_assert_binary!(adjacent, "/", "foo/bar", "foo", "bar")

    bound_local_command_shape = common_multiplicative_parse("a = 1\na /bar")
    common_multiplicative_assert_binary!(bound_local_command_shape, "/", "a /bar", "a", "bar")
    bound_local_array_rhs = common_multiplicative_parse("a = 1\na /[1, 2]")
    common_multiplicative_assert_binary!(bound_local_array_rhs, "/", "a /[1, 2]", "a", "[1, 2]")
    spaced_array_rhs = common_multiplicative_parse("8 / [1, 2]")
    common_multiplicative_assert_binary!(spaced_array_rhs, "/", "8 / [1, 2]", "8", "[1, 2]")
    numeric_command_shape = common_multiplicative_parse("8 /bar")
    common_multiplicative_assert_binary!(numeric_command_shape, "/", "8 /bar", "8", "bar")
    completed_call_command_shape = common_multiplicative_parse("f(x) /bar")
    common_multiplicative_assert_binary!(completed_call_command_shape, "/", "f(x) /bar", "f(x)", "bar")
    spaced_receiver = common_multiplicative_parse("account.amount / bar")
    common_multiplicative_assert_binary!(spaced_receiver, "/", "account.amount / bar", "account.amount", "bar")
    adjacent_receiver_call = common_multiplicative_parse("account.amount()/bar")
    common_multiplicative_assert_binary!(adjacent_receiver_call, "/", "account.amount()/bar", "account.amount()", "bar")
  end

  it "rejects slash-shaped operands after non-command expressions without publishing a partial tree" do
    {
      {"completed call", "read_value() /bar/"},
      {"completed direct call", "f(x) /bar/"},
      {"grouped expression", "(1 + 2) /bar/"},
      {"bound local", "a = 1\na /bar/"},
      {"trailing slash after division", "8 / 2 /"},
      {"trailing modulo after modulo", "8 % 2 %"},
    }.each do |label, source|
      result = common_multiplicative_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
    end
  end

  it "restores slash context across nested division and completed expression operands" do
    nested_source = "8 / (6 / 3)"
    nested = common_multiplicative_parse(nested_source)
    nested.status.should eq(AdamasV2::ParseStatus::Complete), nested.issue.try(&.message)
    nested_tree = nested.tree.not_nil!
    outer = nested_tree.resolve(nested.root.not_nil!)
    outer.name.should eq("/")
    right_group = nested_tree.resolve(outer.children.last)
    right_group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    inner = nested_tree.resolve(right_group.children.first)
    inner.name.should eq("/")
    common_multiplicative_text(nested, inner.name_span.not_nil!).should eq("/")

    completed_receiver = common_multiplicative_parse("read_value() / 2")
    receiver_division = common_multiplicative_assert_binary!(completed_receiver, "/", "read_value() / 2", "read_value()", "2")
    completed_receiver.tree.not_nil!.resolve(receiver_division.children.first).call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)

    receiver_division_result = common_multiplicative_parse("account.amount() / 2")
    receiver_division = common_multiplicative_assert_binary!(receiver_division_result, "/", "account.amount() / 2", "account.amount()", "2")
    receiver_division_result.tree.not_nil!.resolve(receiver_division.children.first).call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)

    grouped = common_multiplicative_parse("(1 + 2) / 3")
    grouped_division = common_multiplicative_assert_binary!(grouped, "/", "(1 + 2) / 3", "(1 + 2)", "3")
    grouped.tree.not_nil!.resolve(grouped_division.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
  end

  it "takes a slash or a percent sign after a value keyword or a member name as an operator" do
    left_operands = ["self", "nil", "true", "false", "begin\n1\nend", "a.end", "a.self", "a.class", "a.if", "a.yield"]
    {"/", "//", "%"}.each do |operator|
      left_operands.each do |left|
        {
          "#{left} #{operator} c",
          "x = #{left} #{operator} c",
          "f(#{left} #{operator} c, k: 1)",
          "[#{left} #{operator} c, /x/]",
          "\"\#{#{left} #{operator} c}\"",
        }.each do |source|
          result = common_multiplicative_parse(source)
          result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{result.issue.try(&.message)}"
          calls = result.tree.not_nil!.nodes.select { |node| node.kind.call? && node.name == operator }
          calls.size.should eq(1), source
          common_multiplicative_text(result, calls.first.span).should eq("#{left} #{operator} c"), source
        end
      end
    end
  end

  it "keeps a slash after a keyword that takes an operand as the start of a regex" do
    ["return /c/", "f(yield /c/)", "super /c/", "self\n/c/", "x = nil\n/c/"].each do |source|
      result = common_multiplicative_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{source.inspect}: #{result.issue.try(&.message)}"
      result.tree.not_nil!.nodes.count(&.kind.regex_literal?).should eq(1), source
    end
  end

  it "keeps /, //, and % from consuming compound assignments or longer slash runs" do
    {
      {"/=", "counter = 8\ncounter /= 2\n"},
      {"//=", "counter = 8\ncounter //= 2\n"},
      {"%=", "counter = 8\ncounter %= 2\n"},
    }.each do |operator, source|
      result = common_multiplicative_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{operator}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      tree.nodes.any? do |node|
        node.kind.call? && node.call_form.try(&.operator?) == true && node.name.in?("/", "//", "%")
      end.should be_false, operator
    end

    {"1 /// 2", "1 ///right"}.each do |source|
      result = common_multiplicative_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), source
      result.tree.should be_nil, source
      result.root.should be_nil, source
    end
  end

  # SyntaxTree validation authenticates the source-owned operator token and
  # its layout. Binding-sensitive command-regex roles are asserted through
  # Parser above, which owns that language-admission decision.
  it "rejects forged division and modulo spans inside literals, comments, and longer tokens" do
    {
      {"string slash", "/", "\"left / right\""},
      {"string floor division", "//", "\"left // right\""},
      {"string modulo", "%", "\"left % right\""},
      {"comment slash", "/", "# left / right\n"},
      {"comment floor division", "//", "# left // right\n"},
      {"comment modulo", "%", "# left % right\n"},
      {"slash assignment", "/", "left /= right"},
      {"triple slash", "//", "left ///right"},
      {"floor assignment", "//", "left //= right"},
      {"percent assignment", "%", "left %= right"},
      {"percent string array", "%", "left %w(right)"},
    }.each do |label, operator, source|
      expect_raises(ArgumentError) do
        common_multiplicative_forged_tree(operator, source)
      end
    end
  end

  it "does not authorize aggregate delimiters or commas inside a root regex" do
    {
      {"root regex", "/[1, 2]/", 1_i64, 7_i64, 2_i64, 3_i64, 5_i64, 6_i64},
      {"command regex", "foo /[1, 2]/", 5_i64, 11_i64, 6_i64, 7_i64, 9_i64, 10_i64},
    }.each do |label, source, array_start, array_end, left_start, left_end, right_start, right_end|
      error = expect_raises(ArgumentError) do
        common_multiplicative_forged_regex_array_tree(
          source,
          array_start,
          array_end,
          left_start,
          left_end,
          right_start,
          right_end,
        )
      end
      error.message.should eq("array elements require source-owned brackets and exact comma/trivia gaps"), label
    end
  end
end

module AdamasV2
  describe "scoped common multiplicative tokens" do
    it "admits slash, floor division, and percent only inside the operator scope and restores its cursor context" do
      { {"/", LexTokenKind::Division}, {"//", LexTokenKind::FloorDivision}, {"%", LexTokenKind::Modulo} }.each do |operator, kind|
        source = "left #{operator} right"
        revision = SourceRevision.capture(
          SourceUnitKey.new("common-multiplicative-token-context", "mem://common-multiplicative-token-context", "root"),
          source.to_slice,
        )
        cursor = TokenCursor.new(revision)
        original_context = cursor.context
        cursor.current_token.not_nil!.value.should eq("left")
        cursor.advance_raw(1)
        cursor.skip_horizontal_and_comments
        checkpoint = cursor.committed_checkpoint
        cursor.raw_item_at(0).should be_a(ParseUnsupported)

        admitted = cursor.with_multiplicative_tokens do
          token = cursor.current_token.not_nil!
          token.kind.should eq(kind)
          token.value.should eq(operator)
          token.span.start_byte.should eq("left ".bytesize.to_i64)
          token.span.end_byte.should eq("left #{operator}".bytesize.to_i64)
          token
        end

        admitted.value.should eq(operator)
        cursor.context.should eq(original_context)
        cursor.committed_checkpoint.same?(checkpoint).should be_true
        cursor.raw_item_at(0).should be_a(ParseUnsupported)
      end
    end

    it "restores the common operator scope after an exception without reusing a scoped lookahead" do
      source = "left % right"
      revision = SourceRevision.capture(
        SourceUnitKey.new("common-multiplicative-exception-context", "mem://common-multiplicative-exception-context", "root"),
        source.to_slice,
      )
      cursor = TokenCursor.new(revision)
      original_context = cursor.context
      cursor.current_token.not_nil!.value.should eq("left")
      cursor.advance_raw(1)
      cursor.skip_horizontal_and_comments
      checkpoint = cursor.committed_checkpoint

      expect_raises(ParserAbort) do
        cursor.with_multiplicative_tokens do
          operator = cursor.current_token.not_nil!
          operator.kind.should eq(LexTokenKind::Modulo)
          raise ParserAbort.new(
            ParseStatus::Unsupported,
            ParseIssue.new(ParseIssueCode::UnsupportedSyntax, "exception restoration probe", operator.span)
          )
        end
      end

      cursor.context.should eq(original_context)
      ordinary = cursor.raw_item_at(0).as(ParseUnsupported)
      ordinary.kind.should eq(LexUnsupportedKind::Syntax)
      cursor.committed_checkpoint.same?(checkpoint).should be_true
      cursor.with_multiplicative_tokens do
        token = cursor.current_token.not_nil!
        token.kind.should eq(LexTokenKind::Modulo)
        token.value.should eq("%")
        token.span.start_byte.should eq(5_i64)
        token.span.end_byte.should eq(6_i64)
      end
      cursor.context.should eq(original_context)
    end
  end
end
