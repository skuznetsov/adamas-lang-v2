require "../spec_helper"

private def common_unary_tilde_result(expression : String, parameters : String? = nil) : AdamasV2::ParseResult
  parameter_list = parameters ? "(#{parameters})" : ""
  body_lines = expression.split('\n').map { |line| "    #{line}" }.join("\n")
  source = "class UnaryTildeProbe\n  def value#{parameter_list}\n#{body_lines}\n  end\nend\n"
  unit = AdamasV2::SourceUnitKey.new("common-unary-tilde-spec", "mem://common-unary-tilde-spec", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision).parse
end

private def common_unary_tilde_method_expression(result : AdamasV2::ParseResult) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  method = tree.nodes.find(&.kind.method_def?).not_nil!
  body = tree.resolve(method.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  body.children.size.should eq(1)
  tree.resolve(body.children.first)
end

private def common_unary_tilde_source_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_unary_tilde_expect_refusal(expression : String) : Nil
  result = common_unary_tilde_result(expression)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), expression
  result.tree.should be_nil
end

private def common_unary_tilde_wire_tree(
  source : String,
  form : AdamasV2::CallForm,
  child_specs : Array(Tuple(String, Int64, Int64)),
  name_span_start : Int64? = nil,
  name_span_end : Int64? = nil,
  call_name : String = "~",
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-unary-tilde-wire", "mem://common-unary-tilde-wire", "root"),
    source.to_slice,
  )
  arena = AdamasV2::ArenaId.create(revision, "common-unary-tilde-wire")
  nodes = [] of AdamasV2::SyntaxNode
  children = [] of AdamasV2::NodeRef

  child_specs.each_with_index do |spec, index|
    child_name, start_byte, end_byte = spec
    child_ref = AdamasV2::NodeRef.new(arena, index.to_i64)
    children << child_ref
    nodes << AdamasV2::SyntaxNode.new(
      child_ref,
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SourceSpan.new(revision, start_byte, end_byte),
      child_name,
      nil,
      [] of AdamasV2::NodeRef,
    )
  end

  name_span = if start_byte = name_span_start
                end_byte = name_span_end || raise ArgumentError.new("missing forged name-span end")
                AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
              else
                nil
              end
  root_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    root_ref,
    AdamasV2::SyntaxNodeKind::Call,
    AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
    call_name,
    nil,
    children,
    form,
    name_span,
  )
  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

private def common_unary_tilde_receiver_shorthand_wire_tree(
  source : String,
  with_argument : Bool,
) : AdamasV2::SyntaxTree
  unit = AdamasV2::SourceUnitKey.new("common-unary-tilde-shorthand-wire", "mem://common-unary-tilde-shorthand-wire", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "common-unary-tilde-shorthand-wire")
  nodes = [] of AdamasV2::SyntaxNode

  receiver_start = source.index("left").not_nil!.to_i64
  receiver_end = receiver_start + 4
  tilde_start = source.index("~").not_nil!.to_i64
  tilde_end = tilde_start + 1
  amp_start = source.index("&.to_s").not_nil!.to_i64
  body_receiver_dot = amp_start + 1
  body_name_start = amp_start + 2
  body_name_end = body_name_start + "to_s".bytesize.to_i64

  receiver_ref = common_unary_tilde_append_wire_node(
    nodes,
    revision,
    arena,
    AdamasV2::SyntaxNodeKind::Var,
    receiver_start,
    receiver_end,
    "left",
    [] of AdamasV2::NodeRef,
  )
  call_children = [receiver_ref]
  if with_argument
    argument_start = source.index("1,").not_nil!.to_i64
    argument_ref = common_unary_tilde_append_wire_node(
      nodes,
      revision,
      arena,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      argument_start,
      argument_start + 1,
      nil,
      [] of AdamasV2::NodeRef,
      value: "1",
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal),
    )
    call_children << argument_ref
  end

  body_receiver_ref = common_unary_tilde_append_wire_node(
    nodes,
    revision,
    arena,
    AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver,
    body_receiver_dot,
    body_receiver_dot,
    nil,
    [] of AdamasV2::NodeRef,
  )
  body_ref = common_unary_tilde_append_wire_node(
    nodes,
    revision,
    arena,
    AdamasV2::SyntaxNodeKind::Call,
    body_receiver_dot,
    body_name_end,
    "to_s",
    [body_receiver_ref],
    AdamasV2::CallForm::Receiver,
    AdamasV2::SourceSpan.new(revision, body_name_start, body_name_end),
  )
  block_ref = common_unary_tilde_append_wire_node(
    nodes,
    revision,
    arena,
    AdamasV2::SyntaxNodeKind::ShorthandBlock,
    amp_start,
    body_name_end,
    nil,
    [body_ref],
  )
  call_children << block_ref
  call_form = with_argument ? AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments : AdamasV2::CallForm::ReceiverParenthesizedShorthand
  root_ref = common_unary_tilde_append_wire_node(
    nodes,
    revision,
    arena,
    AdamasV2::SyntaxNodeKind::Call,
    0_i64,
    source.bytesize.to_i64,
    "~",
    call_children,
    call_form,
    AdamasV2::SourceSpan.new(revision, tilde_start, tilde_end),
  )

  AdamasV2::SyntaxTree.new(revision, arena, root_ref, nodes)
end

private def common_unary_tilde_append_wire_node(
  nodes : Array(AdamasV2::SyntaxNode),
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  kind : AdamasV2::SyntaxNodeKind,
  start_byte : Int64,
  end_byte : Int64,
  name : String?,
  children : Array(AdamasV2::NodeRef),
  form : AdamasV2::CallForm? = nil,
  name_span : AdamasV2::SourceSpan? = nil,
  value : String? = nil,
  integer_literal : AdamasV2::IntegerLiteralPayload? = nil,
) : AdamasV2::NodeRef
  ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    ref,
    kind,
    AdamasV2::SourceSpan.new(revision, start_byte, end_byte),
    name,
    value,
    children,
    form,
    name_span,
    integer_literal: integer_literal,
  )
  ref
end

describe "common unary tilde expressions" do
  it "builds source-spanned one-child operator Calls with a horizontal gap" do
    result = common_unary_tilde_result("~1")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    root = common_unary_tilde_method_expression(result)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    root.call_form.should eq(AdamasV2::CallForm::Operator)
    root.name.should eq("~")
    root.name_span.should be_nil
    root.children.size.should eq(1)
    common_unary_tilde_source_text(result, root.span).should eq("~1")
    number = result.tree.not_nil!.resolve(root.children.first)
    number.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    number.value.should eq("1")

    spaced = common_unary_tilde_result("~ 1")
    spaced.status.should eq(AdamasV2::ParseStatus::Complete), spaced.issue.try(&.message)
    spaced_root = common_unary_tilde_method_expression(spaced)
    spaced_root.name.should eq("~")
    common_unary_tilde_source_text(spaced, spaced_root.span).should eq("~ 1")
  end

  it "recurses for nested tilde and leaves signed-minus numerals unchanged" do
    nested = common_unary_tilde_result("~~1")
    nested.status.should eq(AdamasV2::ParseStatus::Complete), nested.issue.try(&.message)
    tree = nested.tree.not_nil!
    outer = common_unary_tilde_method_expression(nested)
    outer.name.should eq("~")
    inner = tree.resolve(outer.children.first)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    inner.name.should eq("~")
    tree.resolve(inner.children.first).value.should eq("1")

    negative = common_unary_tilde_result("-1")
    negative.status.should eq(AdamasV2::ParseStatus::Complete), negative.issue.try(&.message)
    negative_root = common_unary_tilde_method_expression(negative)
    negative_root.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    negative_root.value.should eq("-1")
  end

  it "preserves local lookup and unary-before-product precedence" do
    local = common_unary_tilde_result("~value", "value : Int32")
    local.status.should eq(AdamasV2::ParseStatus::Complete), local.issue.try(&.message)
    local_tree = local.tree.not_nil!
    local_root = common_unary_tilde_method_expression(local)
    local_root.name.should eq("~")
    operand = local_tree.resolve(local_root.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    operand.name.should eq("value")

    unbound = common_unary_tilde_result("~value")
    unbound.status.should eq(AdamasV2::ParseStatus::Complete), unbound.issue.try(&.message)
    unbound_tree = unbound.tree.not_nil!
    unbound_root = common_unary_tilde_method_expression(unbound)
    unbound_operand = unbound_tree.resolve(unbound_root.children.first)
    unbound_operand.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    unbound_operand.call_form.should eq(AdamasV2::CallForm::Implicit)
    unbound_operand.name.should eq("value")

    precedence = common_unary_tilde_result("~1 + 2")
    precedence.status.should eq(AdamasV2::ParseStatus::Complete), precedence.issue.try(&.message)
    precedence_tree = precedence.tree.not_nil!
    addition = common_unary_tilde_method_expression(precedence)
    addition.name.should eq("+")
    precedence_tree.resolve(addition.children.first).name.should eq("~")
    precedence_tree.resolve(addition.children.last).value.should eq("2")

    product_precedence = common_unary_tilde_result("~1 * 2 + 3")
    product_precedence.status.should eq(AdamasV2::ParseStatus::Complete), product_precedence.issue.try(&.message)
    product_precedence_tree = product_precedence.tree.not_nil!
    sum = common_unary_tilde_method_expression(product_precedence)
    sum.name.should eq("+")
    product = product_precedence_tree.resolve(sum.children.first)
    product.name.should eq("*")
    product_precedence_tree.resolve(product.children.first).name.should eq("~")
    product_precedence_tree.resolve(product.children.last).value.should eq("2")
    product_precedence_tree.resolve(sum.children.last).value.should eq("3")
  end

  it "matches the parenthesized UInt32 subtraction in the RMASK production" do
    statement = "RMASK = ~(RLOCK - 1_u32)"
    source = "class RmaskProductionProbe\n  #{statement}\nend\n"
    unit = AdamasV2::SourceUnitKey.new("common-unary-tilde-rmask", "mem://common-unary-tilde-rmask", "root")
    revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
    result = AdamasV2::Parser.new(revision).parse
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    assignment.children.size.should eq(2)
    common_unary_tilde_source_text(result, assignment.span).should eq(statement)

    tilde = tree.nodes.find { |node| node.kind.call? && node.name == "~" }.not_nil!
    tilde.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    tilde.call_form.should eq(AdamasV2::CallForm::Operator)
    tilde.name.should eq("~")
    tilde.children.size.should eq(1)
    common_unary_tilde_source_text(result, tilde.span).should eq("~(RLOCK - 1_u32)")

    parentheses = tree.resolve(tilde.children.first)
    parentheses.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    parentheses.children.size.should eq(1)
    common_unary_tilde_source_text(result, parentheses.span).should eq("(RLOCK - 1_u32)")

    subtraction = tree.resolve(parentheses.children.first)
    subtraction.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    subtraction.call_form.should eq(AdamasV2::CallForm::Operator)
    subtraction.name.should eq("-")
    subtraction.children.size.should eq(2)
    common_unary_tilde_source_text(result, subtraction.span).should eq("RLOCK - 1_u32")
    common_unary_tilde_source_text(result, subtraction.name_span.not_nil!).should eq("-")

    right = tree.resolve(subtraction.children.last)
    right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    right.integer_literal.not_nil!.kind.should eq(AdamasV2::IntegerLiteralKind::DecimalUInt32)
    right.integer_literal.not_nil!.value.should eq(1_u64)
    common_unary_tilde_source_text(result, right.span).should eq("1_u32")
  end

  it "keeps infix and composite regexp operators outside the slice" do
    ["1 ~ 2", "1 =~ 2", "1 !~ 2"].each do |expression|
      common_unary_tilde_expect_refusal(expression)
    end

    ["value =~ 2", "value !~ 2"].each do |expression|
      assignable_composite = common_unary_tilde_result(expression, "value : Int32")
      assignable_composite.status.should_not eq(AdamasV2::ParseStatus::Complete), expression
      assignable_composite.tree.should be_nil
    end
  end

  it "keeps transfer operands outside the slice" do
    ["~break", "~next", "~return"].each do |expression|
      common_unary_tilde_expect_refusal(expression)
    end
  end

  it "accepts horizontal, LF, CRLF, and comment trivia after the prefix" do
    [
      {"~ 1", "~ 1"},
      {"~\n1", "~\n    1"},
      {"~\r\n1", "~\r\n    1"},
      {"~ # comment\n1", "~ # comment\n    1"},
    ].each do |expression, expected_span|
      result = common_unary_tilde_result(expression)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      root = common_unary_tilde_method_expression(result)
      root.call_form.should eq(AdamasV2::CallForm::Operator)
      root.name.should eq("~")
      common_unary_tilde_source_text(result, root.span).should eq(expected_span)
      tree = result.tree.not_nil!
      root.children.size.should eq(1)
      operand = tree.resolve(root.children.first)
      operand.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      operand.value.should eq("1")
    end
  end

  it "keeps dot-suffix tilde calls distinct from prefix unary calls" do
    {
      {"left.~", AdamasV2::SyntaxNodeKind::Call},
      {"1.~", AdamasV2::SyntaxNodeKind::NumberLiteral},
    }.each do |source, receiver_kind|
      result = common_unary_tilde_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      call = common_unary_tilde_method_expression(result)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.call_form.should eq(AdamasV2::CallForm::Receiver)
      call.name.should eq("~")
      call.children.size.should eq(1)
      common_unary_tilde_source_text(result, call.span).should eq(source)
      common_unary_tilde_source_text(result, call.name_span.not_nil!).should eq("~")
      receiver = tree.resolve(call.children.first)
      receiver.kind.should eq(receiver_kind)
      common_unary_tilde_source_text(result, receiver.span).should eq(source[0...source.index('.').not_nil!])
    end
  end

  it "preserves source-authenticated receiver tilde calls across existing argument forms" do
    cases = [] of Tuple(String, String?, AdamasV2::SyntaxNodeKind, AdamasV2::CallForm, Int32)
    cases << {"left.~", "left : Int32", AdamasV2::SyntaxNodeKind::Var, AdamasV2::CallForm::Receiver, 1}
    cases << {"left.~()", "left : Int32", AdamasV2::SyntaxNodeKind::Var, AdamasV2::CallForm::ReceiverParenthesized, 1}
    cases << {"left.~(1)", "left : Int32", AdamasV2::SyntaxNodeKind::Var, AdamasV2::CallForm::ReceiverParenthesized, 2}
    cases << {"left.~(1, 2)", "left : Int32", AdamasV2::SyntaxNodeKind::Var, AdamasV2::CallForm::ReceiverParenthesized, 3}
    cases << {"left.~ 1", "left : Int32", AdamasV2::SyntaxNodeKind::Var, AdamasV2::CallForm::ReceiverCommandArguments, 2}
    cases << {"1.~", nil, AdamasV2::SyntaxNodeKind::NumberLiteral, AdamasV2::CallForm::Receiver, 1}
    cases << {"1.~()", nil, AdamasV2::SyntaxNodeKind::NumberLiteral, AdamasV2::CallForm::ReceiverParenthesized, 1}
    cases << {"1.~(2)", nil, AdamasV2::SyntaxNodeKind::NumberLiteral, AdamasV2::CallForm::ReceiverParenthesized, 2}
    cases << {"1.~(2, 3)", nil, AdamasV2::SyntaxNodeKind::NumberLiteral, AdamasV2::CallForm::ReceiverParenthesized, 3}
    cases << {"1.~ 2", nil, AdamasV2::SyntaxNodeKind::NumberLiteral, AdamasV2::CallForm::ReceiverCommandArguments, 2}

    cases.each do |expression, parameters, receiver_kind, form, child_count|
      result = common_unary_tilde_result(expression, parameters)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{expression}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      call = common_unary_tilde_method_expression(result)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.call_form.should eq(form)
      call.name.should eq("~")
      call.children.size.should eq(child_count)
      common_unary_tilde_source_text(result, call.span).should eq(expression)
      common_unary_tilde_source_text(result, call.name_span.not_nil!).should eq("~")

      receiver = tree.resolve(call.children.first)
      receiver.kind.should eq(receiver_kind)
      receiver_text = if expression.starts_with?("left")
                        "left"
                      else
                        "1"
                      end
      common_unary_tilde_source_text(result, receiver.span).should eq(receiver_text)

      if child_count > 1
        first_argument = tree.resolve(call.children[1])
        if expression.includes?("value:")
          first_argument.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
          first_argument.name.should eq("value")
        else
          first_argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        end
      end
    end
  end

  it "keeps source-authenticated receiver tilde shorthand call forms structurally valid" do
    cases = [
      {"left.~(&.to_s)", false, AdamasV2::CallForm::ReceiverParenthesizedShorthand, 2},
      {"left.~(1, &.to_s)", true, AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments, 3},
    ] of Tuple(String, Bool, AdamasV2::CallForm, Int32)

    cases.each do |expression, with_argument, form, child_count|
      # The lexer/parser has always refused this receiver shorthand because `~`
      # is not an identifier token in its argument-slot classifier. This wire
      # tree isolates the structural validator's existing source-owned route.
      parsed = common_unary_tilde_result(expression, "left : Int32")
      parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), parsed.issue.try(&.message)
      parsed.tree.should be_nil

      tree = common_unary_tilde_receiver_shorthand_wire_tree(expression, with_argument)
      call = tree.resolve(tree.root)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.call_form.should eq(form)
      call.name.should eq("~")
      call.children.size.should eq(child_count)
      call.name_span.not_nil!.start_byte.should eq(expression.index("~").not_nil!.to_i64)
      call.name_span.not_nil!.end_byte.should eq(call.name_span.not_nil!.start_byte + 1)
      String.new(tree.revision.bytes[call.span.start_byte.to_i...call.span.end_byte.to_i]).should eq(expression)

      receiver = tree.resolve(call.children.first)
      receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      receiver.name.should eq("left")
      String.new(tree.revision.bytes[receiver.span.start_byte.to_i...receiver.span.end_byte.to_i]).should eq("left")

      if with_argument
        argument = tree.resolve(call.children[1])
        argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        String.new(tree.revision.bytes[argument.span.start_byte.to_i...argument.span.end_byte.to_i]).should eq("1")
      end

      block = tree.resolve(call.children.last)
      block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
      block.children.size.should eq(1)
      body = tree.resolve(block.children.first)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      body.call_form.should eq(AdamasV2::CallForm::Receiver)
      body.name.should eq("to_s")
      body.name_span.not_nil!.start_byte.should eq(expression.index("to_s").not_nil!.to_i64)
      body.name_span.not_nil!.end_byte.should eq(body.name_span.not_nil!.start_byte + "to_s".bytesize.to_i64)
      String.new(tree.revision.bytes[body.span.start_byte.to_i...body.span.end_byte.to_i]).should eq(".to_s")
      body_receiver = tree.resolve(body.children.first)
      body_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
      body_receiver.span.start_byte.should eq(expression.index("&.to_s").not_nil!.to_i64 + 1)
      body_receiver.span.end_byte.should eq(body_receiver.span.start_byte)
    end
  end

  it "preserves source-authenticated receiver tilde named arguments" do
    ordinary_receiver = common_unary_tilde_result("left.run(value: 1)", "left : Int32")
    ordinary_receiver.status.should eq(AdamasV2::ParseStatus::Complete), ordinary_receiver.issue.try(&.message)
    ordinary_call = common_unary_tilde_method_expression(ordinary_receiver)
    ordinary_call.name.should eq("run")
    ordinary_argument = ordinary_receiver.tree.not_nil!.resolve(ordinary_call.children[1])
    ordinary_argument.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)

    cases = [
      {"left.~(value: 1)", "left : Int32", AdamasV2::SyntaxNodeKind::Var, AdamasV2::CallForm::ReceiverParenthesized},
      {"1.~(value: 2)", nil, AdamasV2::SyntaxNodeKind::NumberLiteral, AdamasV2::CallForm::ReceiverParenthesized},
    ] of Tuple(String, String?, AdamasV2::SyntaxNodeKind, AdamasV2::CallForm)

    cases.each do |expression, parameters, receiver_kind, form|
      result = common_unary_tilde_result(expression, parameters)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{expression}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      call = common_unary_tilde_method_expression(result)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.call_form.should eq(form)
      call.name.should eq("~")
      call.children.size.should eq(2)
      common_unary_tilde_source_text(result, call.span).should eq(expression)
      common_unary_tilde_source_text(result, call.name_span.not_nil!).should eq("~")
      receiver = tree.resolve(call.children.first)
      receiver.kind.should eq(receiver_kind)
      receiver_text = expression.starts_with?("left") ? "left" : "1"
      common_unary_tilde_source_text(result, receiver.span).should eq(receiver_text)
      argument = tree.resolve(call.children[1])
      argument.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
      argument.name.should eq("value")
    end
  end

  it "captures source-authenticated named receiver command tilde calls" do
    expression = "left.~ value: 1"
    result = common_unary_tilde_result(expression, "left : Int32")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = common_unary_tilde_method_expression(result)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverCommandArguments)
    call.name.should eq("~")
    common_unary_tilde_source_text(result, call.span).should eq(expression)
    common_unary_tilde_source_text(result, call.name_span.not_nil!).should eq("~")

    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("left")
    common_unary_tilde_source_text(result, receiver.span).should eq("left")

    named_argument = tree.resolve(call.children[1])
    named_argument.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    named_argument.name.should eq("value")
    common_unary_tilde_source_text(result, named_argument.span).should eq("value: 1")
    value = tree.resolve(named_argument.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("1")
    common_unary_tilde_source_text(result, value.span).should eq("1")
  end

  it "preserves ordinary bare-decimal and member-suffix shapes" do
    bare_decimal = common_unary_tilde_result("12")
    bare_decimal.status.should eq(AdamasV2::ParseStatus::Complete), bare_decimal.issue.try(&.message)
    bare_decimal_root = common_unary_tilde_method_expression(bare_decimal)
    bare_decimal_root.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    bare_decimal_root.value.should eq("12")

    float = common_unary_tilde_result("12.5")
    float.status.should eq(AdamasV2::ParseStatus::Complete), float.issue.try(&.message)
    float_root = common_unary_tilde_method_expression(float)
    float_root.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    float_root.integer_literal.should be_nil
    float_root.float_literal.not_nil!.kind.should eq(AdamasV2::FloatLiteralKind::Float64)
    float_root.float_literal.not_nil!.raw_spelling.should eq("12.5")
    common_unary_tilde_source_text(float, float_root.span).should eq("12.5")

    trailing_dot = common_unary_tilde_result("12.")
    trailing_dot.status.should_not eq(AdamasV2::ParseStatus::Complete)
    trailing_dot.tree.should be_nil

    member = common_unary_tilde_result("12.to_s")
    member.status.should eq(AdamasV2::ParseStatus::Complete), member.issue.try(&.message)
    member_root = common_unary_tilde_method_expression(member)
    member_root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    member_root.call_form.should eq(AdamasV2::CallForm::Receiver)
    member_root.name.should eq("to_s")
    member_receiver = member.tree.not_nil!.resolve(member_root.children.first)
    member_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    common_unary_tilde_source_text(member, member_receiver.span).should eq("12")

    decimal_tilde = common_unary_tilde_result("12.~")
    decimal_tilde.status.should eq(AdamasV2::ParseStatus::Complete), decimal_tilde.issue.try(&.message)
    decimal_tilde_root = common_unary_tilde_method_expression(decimal_tilde)
    decimal_tilde_root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    decimal_tilde_root.call_form.should eq(AdamasV2::CallForm::Receiver)
    decimal_tilde_root.name.should eq("~")
    decimal_receiver = decimal_tilde.tree.not_nil!.resolve(decimal_tilde_root.children.first)
    decimal_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    decimal_receiver.value.should eq("12")
    common_unary_tilde_source_text(decimal_tilde, decimal_receiver.span).should eq("12")
  end

  it "rejects forged two-child binary tilde Calls" do
    source = "left ~ right"
    operator_start = source.index("~").not_nil!.to_i64
    expect_raises(ArgumentError) do
      common_unary_tilde_wire_tree(
        source,
        AdamasV2::CallForm::Operator,
        [
          {"left", 0_i64, 4_i64},
          {"right", 7_i64, source.bytesize.to_i64},
        ],
        operator_start,
        operator_start + 1,
      )
    end
  end

  it "rejects forged implicit and direct tilde Calls, plus a receiver without dot syntax" do
    expect_raises(ArgumentError) do
      common_unary_tilde_wire_tree("~", AdamasV2::CallForm::Implicit, [] of Tuple(String, Int64, Int64), 0_i64, 1_i64)
    end
    expect_raises(ArgumentError) do
      common_unary_tilde_wire_tree("~()", AdamasV2::CallForm::ParenthesizedDirect, [] of Tuple(String, Int64, Int64), 0_i64, 1_i64)
    end

    source = "left ~"
    tilde_start = source.index("~").not_nil!.to_i64
    expect_raises(ArgumentError) do
      common_unary_tilde_wire_tree(
        source,
        AdamasV2::CallForm::Receiver,
        [{"left", 0_i64, 4_i64}],
        tilde_start,
        tilde_start + 1,
      )
    end
  end

  it "rejects operator names forged as implicit or direct calls" do
    expect_raises(ArgumentError) do
      common_unary_tilde_wire_tree(
        "|",
        AdamasV2::CallForm::Implicit,
        [] of Tuple(String, Int64, Int64),
        0_i64,
        1_i64,
        call_name: "|",
      )
    end

    expect_raises(ArgumentError) do
      common_unary_tilde_wire_tree(
        "|()",
        AdamasV2::CallForm::ParenthesizedDirect,
        [] of Tuple(String, Int64, Int64),
        0_i64,
        1_i64,
        call_name: "|",
      )
    end
  end
end
