require "../spec_helper"

private enum OrdinaryExpressionAmbiguityWrapper
  TopLevel
  FreeFunction
  NominalMethod
end

private def ordinary_expression_ambiguity_wrappers : Array(Tuple(OrdinaryExpressionAmbiguityWrapper, String))
  [
    {OrdinaryExpressionAmbiguityWrapper::TopLevel, "top-level"},
    {OrdinaryExpressionAmbiguityWrapper::FreeFunction, "free-function"},
    {OrdinaryExpressionAmbiguityWrapper::NominalMethod, "nominal-method"},
  ]
end

private def ordinary_expression_ambiguity_source(
  wrapper : OrdinaryExpressionAmbiguityWrapper,
  body : String,
) : String
  lines = body.split('\n')
  case wrapper
  when .top_level?
    "#{body}\n"
  when .free_function?
    indented = lines.map { |line| "  #{line}" }.join('\n')
    "def f() : Int32\n#{indented}\nend\n"
  when .nominal_method?
    indented = lines.map { |line| "    #{line}" }.join('\n')
    "class C\n  def f\n#{indented}\n  end\nend\n"
  else
    raise "unknown wrapper"
  end
end

private def ordinary_expression_ambiguity_body_span_text(
  wrapper : OrdinaryExpressionAmbiguityWrapper,
  body : String,
) : String
  indent = case wrapper
           when .top_level?      then ""
           when .free_function?  then "  "
           when .nominal_method? then "    "
           else                       raise "unknown wrapper"
           end
  body.split('\n').each_with_index.map do |line, index|
    index == 0 ? line : "#{indent}#{line}"
  end.join('\n')
end

private def ordinary_expression_ambiguity_parse(
  wrapper : OrdinaryExpressionAmbiguityWrapper,
  body : String,
  label : String,
) : AdamasV2::ParseResult
  source = ordinary_expression_ambiguity_source(wrapper, body)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "ordinary-expression-ambiguity-spec",
      "mem://ordinary-expression-ambiguity-spec/#{label}",
      "root"
    ),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def ordinary_expression_ambiguity_text(
  result : AdamasV2::ParseResult,
  span : AdamasV2::SourceSpan,
) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def ordinary_expression_ambiguity_complete!(
  result : AdamasV2::ParseResult,
  label : String,
) : AdamasV2::SyntaxTree
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.root.should_not be_nil
  result.tree.not_nil!
end

private def ordinary_expression_ambiguity_node(
  result : AdamasV2::ParseResult,
  kind : AdamasV2::SyntaxNodeKind,
  source_text : String,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  matches = tree.nodes.select do |node|
    node.kind == kind && ordinary_expression_ambiguity_text(result, node.span) == source_text
  end
  matches.size.should eq(1), "expected one #{kind} spanning #{source_text.inspect}"
  matches.first
end

private def ordinary_expression_ambiguity_operator(
  result : AdamasV2::ParseResult,
  source_text : String,
  operator : String,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  matches = tree.nodes.select do |node|
    node.kind.call? &&
      node.call_form == AdamasV2::CallForm::Operator &&
      node.name == operator &&
      ordinary_expression_ambiguity_text(result, node.span) == source_text
  end
  matches.size.should eq(1), "expected one #{operator} operator spanning #{source_text.inspect}"
  matches.first
end

private def ordinary_expression_ambiguity_assert_command_or_unsupported!(
  result : AdamasV2::ParseResult,
  label : String,
  source_text : String,
  splat : Bool,
) : Nil
  case result.status
  when AdamasV2::ParseStatus::Unsupported
    fail "#{label}: splat command arguments are now admitted" if splat
    result.issue.should_not be_nil, label
    result.root.should be_nil, label
    result.tree.should be_nil, label
  when AdamasV2::ParseStatus::Complete
    tree = result.tree.not_nil!
    matches = tree.nodes.select do |node|
      node.kind.call? &&
        node.call_form == AdamasV2::CallForm::ImplicitArguments &&
        node.name == "probe" &&
        ordinary_expression_ambiguity_text(result, node.span) == source_text
    end
    matches.size.should eq(1), "#{label}: command-call AST must own the complete source form"
    command = matches.first
    command.children.size.should eq(1), label
    argument = tree.resolve(command.children.first)
    if splat
      argument.kind.should eq(AdamasV2::SyntaxNodeKind::CallArgumentSplat), label
      argument.children.size.should eq(1), label
      ordinary_expression_ambiguity_text(result, argument.span).should eq("*2"), label
      number = tree.resolve(argument.children.first)
      number.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), label
      ordinary_expression_ambiguity_text(result, number.span).should eq("2"), label
    else
      argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), label
      ordinary_expression_ambiguity_text(result, argument.span).should eq("-2"), label
    end
  else
    fail "#{label}: expected Complete command-call shape or tree-free Unsupported, got #{result.status}"
  end
end

describe "ordinary expression command/operator ambiguities" do
  it "parses unbound adjacent minus as a binary operator, not a command argument" do
    ordinary_expression_ambiguity_wrappers.each do |wrapper, wrapper_name|
      label = "#{wrapper_name}-adjacent-minus"
      result = ordinary_expression_ambiguity_parse(wrapper, "probe-2", label)
      tree = ordinary_expression_ambiguity_complete!(result, label)
      operator = ordinary_expression_ambiguity_operator(result, "probe-2", "-")
      operator.name_span.should_not be_nil
      ordinary_expression_ambiguity_text(result, operator.name_span.not_nil!).should eq("-")
      operator.children.size.should eq(2)

      left = tree.resolve(operator.children.first)
      left.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      left.call_form.should eq(AdamasV2::CallForm::Implicit)
      left.name.should eq("probe")
      left.children.should be_empty

      right = tree.resolve(operator.children.last)
      right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      ordinary_expression_ambiguity_text(result, right.span).should eq("2")
    end
  end

  it "uses the preceding local binding as the left operand of subtraction" do
    body = "probe = 1\nprobe -2"
    ordinary_expression_ambiguity_wrappers.each do |wrapper, wrapper_name|
      label = "#{wrapper_name}-bound-minus"
      result = ordinary_expression_ambiguity_parse(wrapper, body, label)
      tree = ordinary_expression_ambiguity_complete!(result, label)

      assignment = ordinary_expression_ambiguity_node(result, AdamasV2::SyntaxNodeKind::Assign, "probe = 1")
      assignment.children.size.should eq(2)
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("probe")
      value = tree.resolve(assignment.children.last)
      value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      ordinary_expression_ambiguity_text(result, value.span).should eq("1")

      operator = ordinary_expression_ambiguity_operator(result, "probe -2", "-")
      operator.name_span.should_not be_nil
      ordinary_expression_ambiguity_text(result, operator.name_span.not_nil!).should eq("-")
      operator.children.size.should eq(2)
      left = tree.resolve(operator.children.first)
      left.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      left.name.should eq("probe")
      right = tree.resolve(operator.children.last)
      right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      ordinary_expression_ambiguity_text(result, right.span).should eq("2")
    end
  end

  it "keeps an explicit zero-argument call as the left operand of subtraction" do
    ordinary_expression_ambiguity_wrappers.each do |wrapper, wrapper_name|
      label = "#{wrapper_name}-explicit-call-minus"
      result = ordinary_expression_ambiguity_parse(wrapper, "probe() -2", label)
      tree = ordinary_expression_ambiguity_complete!(result, label)
      operator = ordinary_expression_ambiguity_operator(result, "probe() -2", "-")
      operator.children.size.should eq(2)

      left = tree.resolve(operator.children.first)
      left.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      left.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
      left.name.should eq("probe")
      left.children.should be_empty
      ordinary_expression_ambiguity_text(result, left.span).should eq("probe()")

      right = tree.resolve(operator.children.last)
      right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      ordinary_expression_ambiguity_text(result, right.span).should eq("2")
    end
  end

  it "keeps a newline before unary plus as a statement separator" do
    body = "probe = 1\nprobe\n+2"
    ordinary_expression_ambiguity_wrappers.each do |wrapper, wrapper_name|
      label = "#{wrapper_name}-newline-plus"
      result = ordinary_expression_ambiguity_parse(wrapper, body, label)
      tree = ordinary_expression_ambiguity_complete!(result, label)
      expressions = ordinary_expression_ambiguity_node(
        result,
        AdamasV2::SyntaxNodeKind::Expressions,
        ordinary_expression_ambiguity_body_span_text(wrapper, body)
      )
      expressions.children.size.should eq(3)

      assignment = tree.resolve(expressions.children[0])
      assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      ordinary_expression_ambiguity_text(result, assignment.span).should eq("probe = 1")
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("probe")

      local_read = tree.resolve(expressions.children[1])
      local_read.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      local_read.name.should eq("probe")
      positive_literal = tree.resolve(expressions.children[2])
      positive_literal.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      ordinary_expression_ambiguity_text(result, positive_literal.span).should eq("+2")

      first_gap = ordinary_expression_ambiguity_text(
        result,
        AdamasV2::SourceSpan.new(result.revision, assignment.span.end_byte, local_read.span.start_byte)
      )
      second_gap = ordinary_expression_ambiguity_text(
        result,
        AdamasV2::SourceSpan.new(result.revision, local_read.span.end_byte, positive_literal.span.start_byte)
      )
      first_gap.should contain('\n')
      second_gap.should contain('\n')
      tree.nodes.none? do |node|
        node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == "+"
      end.should be_true
    end
  end

  it "parses an unbound negative-number command argument in each wrapper" do
    ordinary_expression_ambiguity_wrappers.each do |wrapper, wrapper_name|
      label = "#{wrapper_name}-unbound-negative-command"
      result = ordinary_expression_ambiguity_parse(wrapper, "probe -2", label)
      ordinary_expression_ambiguity_complete!(result, label)
      ordinary_expression_ambiguity_assert_command_or_unsupported!(result, label, "probe -2", false)
    end
  end

  it "preserves the unbound splat command-call shape in each wrapper" do
    ordinary_expression_ambiguity_wrappers.each do |wrapper, wrapper_name|
      label = "#{wrapper_name}-unbound-splat-command"
      result = ordinary_expression_ambiguity_parse(wrapper, "probe *2", label)
      ordinary_expression_ambiguity_assert_command_or_unsupported!(result, label, "probe *2", true)
    end
  end
end
