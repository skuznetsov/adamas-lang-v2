require "../spec_helper"
require "file_utils"
require "json"
require "digest/sha256"
require "../support/toolchain_manifest"

private def top_level_path_receiver_fixture : JSON::Any
  JSON.parse(File.read("spec/frontend/fixtures/top_level_path_receiver_call_pin_ast_v1.json"))
end

private def top_level_path_receiver_rows : Array(JSON::Any)
  top_level_path_receiver_fixture["rows"].as_a
end

private def top_level_path_receiver_row(id : String) : JSON::Any
  top_level_path_receiver_rows.find { |row| row["id"].as_s == id }.not_nil!
end

private def top_level_path_receiver_pin_node_count(node : JSON::Any) : Int64
  1_i64 + node["children"].as_a.sum do |child|
    top_level_path_receiver_pin_node_count(child["node"])
  end
end

private def top_level_path_receiver_source(id : String) : String
  row = top_level_path_receiver_row(id)
  source = row["source"].as_s
  source.bytesize.should eq(row["source_bytes"].as_i), id
  Digest::SHA256.hexdigest(source).should eq(row["source_sha256"].as_s), id
  source
end

private def top_level_path_receiver_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("top-level-path-receiver-call", "mem://top-level-path-receiver-call/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def top_level_path_receiver_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def top_level_path_receiver_class_name(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  node.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
  node.children.size.should eq(2)
  path = tree.resolve(node.children.first)
  path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  path.path_is_absolute.should be_false
  path.children.size.should eq(1)
  tree.resolve(path.children.first).name.not_nil!
end

private def top_level_path_receiver_assert_call(
  tree : AdamasV2::SyntaxTree,
  call : AdamasV2::SyntaxNode,
  expected_owner : String,
  expected_member : String,
  expected_arguments : Int32,
) : Nil
  call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
  call.children.size.should eq(expected_arguments + 1)
  call.name.should eq(expected_member)

  name_span = call.name_span.not_nil!
  top_level_path_receiver_text(tree, name_span).should eq(expected_member)

  receiver = tree.resolve(call.children.first)
  receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  receiver.path_is_absolute.should be_false
  receiver.children.size.should eq(1)
  segment = tree.resolve(receiver.children.first)
  segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
  segment.name.should eq(expected_owner)
  top_level_path_receiver_text(tree, segment.span).should eq(expected_owner)

  call_text = top_level_path_receiver_text(tree, call.span)
  call_text.should start_with("#{expected_owner}.#{expected_member}(")
  call_text.should end_with(")")
  if expected_arguments == 1
    argument = tree.resolve(call.children.last)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  end
end

private def top_level_path_receiver_assert_method_call(
  tree : AdamasV2::SyntaxTree,
  call : AdamasV2::SyntaxNode,
  expected_form : AdamasV2::CallForm,
  expected_owner_segments : Array(String),
  expected_arguments : Int32 = 0,
) : Nil
  call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  call.name.should eq("answer")
  call.call_form.should eq(expected_form)
  call.children.size.should eq(expected_arguments + 1)
  receiver = tree.resolve(call.children.first)
  receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  receiver.path_is_absolute.should be_false
  receiver.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(expected_owner_segments)
  top_level_path_receiver_text(tree, receiver.span).should eq(expected_owner_segments.join("::"))
  top_level_path_receiver_text(tree, call.name_span.not_nil!).should eq("answer")
end

private def top_level_path_receiver_assert_row(
  id : String,
  expected_classes : Array(String),
  expected_owners : Array(String),
  expected_member : String,
  expected_argument_counts : Array(Int32),
  composed_operator : Bool = false,
) : Nil
  source = top_level_path_receiver_source(id)
  result = top_level_path_receiver_parse(source, id)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{id}: #{result.issue.try(&.message)}"
  tree = result.tree.not_nil!
  root = tree.resolve(tree.root)
  root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions), id
  root.children.size.should eq(expected_classes.size + 1), id

  expected_classes.each_with_index do |expected_name, index|
    declaration = tree.resolve(root.children[index])
    top_level_path_receiver_class_name(tree, declaration).should eq(expected_name), id
  end

  expected_calls = tree.nodes.select do |node|
    node.kind.call? && node.call_form == AdamasV2::CallForm::ReceiverParenthesized && node.name == expected_member
  end.sort_by(&.span.start_byte)
  expected_calls.size.should eq(expected_owners.size), id
  expected_calls.each_with_index do |call, index|
    top_level_path_receiver_assert_call(
      tree,
      call,
      expected_owners[index],
      expected_member,
      expected_argument_counts[index]
    )
  end

  final_expression = tree.resolve(root.children.last)
  if composed_operator
    final_expression.kind.should eq(AdamasV2::SyntaxNodeKind::Call), id
    final_expression.name.should eq("+"), id
    final_expression.call_form.should eq(AdamasV2::CallForm::Operator), id
    final_expression.children.size.should eq(2), id
    final_expression.children.map { |ref| tree.resolve(ref).ref }.should eq(expected_calls.map(&.ref)), id
  else
    final_expression.ref.should eq(expected_calls.first.ref), id
  end
end

private def top_level_path_receiver_assert_tree_free(source : String, label : String) : Nil
  result = top_level_path_receiver_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
  result.tree.should be_nil, label
  result.root.should be_nil, label
  result.issue.should_not be_nil, label
end

describe "top-level relative Path receiver calls" do
  it "binds the frozen five-row fixture to its measured Pin source identities" do
    fixture = top_level_path_receiver_fixture
    fixture["schema"].as_i.should eq(1)
    fixture["profile"].as_s.should eq("top-level-path-receiver-call-pin-ast-fixture-v1")
    fixture["projection_profile"].as_s.should eq("top-level-path-receiver-call-v1")
    fixture["pin"]["version"].as_s.should eq("1.21.1")
    fixture["pin"]["commit"].as_s.should eq("73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef")

    rows = fixture["rows"].as_a
    rows.size.should eq(5)
    rows.sum { |row| row["source_bytes"].as_i }.should eq(410)
    rows.sum { |row| row["pin_node_count"].as_i }.should eq(55)
    rows.each do |row|
      source = row["source"].as_s
      row["pin_status"].as_s.should eq("Accepted"), row["id"].as_s
      source.bytesize.should eq(row["source_bytes"].as_i), row["id"].as_s
      Digest::SHA256.hexdigest(source).should eq(row["source_sha256"].as_s), row["id"].as_s
      top_level_path_receiver_pin_node_count(row["pin_ast"]).should eq(row["pin_node_count"].as_i), row["id"].as_s
    end
  end

  it "parses the same-name owner calls in source order without resolving their owners" do
    top_level_path_receiver_assert_row(
      "two-owner-same-name-positive",
      ["Left", "Right"],
      ["Left", "Right"],
      "answer",
      [0, 0],
      composed_operator: true
    )
  end

  it "retains owner-Path call syntax without asserting method lookup" do
    top_level_path_receiver_assert_row(
      "wrong-owner-no-global-fallback",
      ["Left", "Right"],
      ["Left"],
      "answer",
      [0]
    )
  end

  it "parses a missing-method call as syntax without claiming lookup success" do
    top_level_path_receiver_assert_row(
      "missing-owner-method",
      ["Left"],
      ["Left"],
      "absent",
      [0]
    )
  end

  it "parses the wrong-arity call shape without claiming semantic validity" do
    top_level_path_receiver_assert_row(
      "wrong-arity-call",
      ["Left"],
      ["Left"],
      "answer",
      [1]
    )
  end

  it "preserves the measured scalar arithmetic control" do
    source = top_level_path_receiver_source("scalar-parser-control")
    result = top_level_path_receiver_parse(source, "scalar-parser-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    root.name.should eq("+")
    root.call_form.should eq(AdamasV2::CallForm::Operator)
    root.children.size.should eq(2)
    tree.nodes.size.should eq(3)
  end

  it "preserves the existing ParenthesizedDirect scalar call" do
    result = top_level_path_receiver_parse("answer()\n", "direct-scalar-call")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.resolve(tree.root)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("answer")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
  end

  it "keeps top-level Path receiver-call admission in either ternary arm" do
    {
      {"true-arm", "true ? Left.answer() : 2", 1},
      {"false-arm", "true ? 2 : Left.answer()", 2},
    }.each do |arm, expression, arm_index|
      source = "#{expression}\n"
      result = top_level_path_receiver_parse(source, "ternary-#{arm}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{arm}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      ternary = tree.resolve(tree.root)
      ternary.kind.ternary?.should be_true
      call = tree.resolve(ternary.children[arm_index])
      top_level_path_receiver_assert_call(tree, call, "Left", "answer", 0)
    end
  end

  it "keeps the existing nominal method-body Path receiver call admitted" do
    source = <<-CRYSTAL
      class PathReceiverMethodProbe
        def run : Int32
          Left.answer()
        end
      end
      CRYSTAL
    result = top_level_path_receiver_parse(source, "nominal-method-body")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    calls = tree.nodes.select do |node|
      node.kind.call? && node.name == "answer" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end
    calls.size.should eq(1)
    top_level_path_receiver_assert_call(tree, calls.first, "Left", "answer", 0)
  end

  it "retains Path receiver calls through assignments, arguments, groups, and operators" do
    assignment = top_level_path_receiver_parse("result = Left.answer()\n", "assignment-rhs")
    assignment.status.should eq(AdamasV2::ParseStatus::Complete), assignment.issue.try(&.message)
    assignment_tree = assignment.tree.not_nil!
    assignment_root = assignment_tree.resolve(assignment_tree.root)
    assignment_root.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target = assignment_tree.resolve(assignment_root.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("result")
    answer = assignment_tree.resolve(assignment_root.children.last)
    top_level_path_receiver_assert_method_call(assignment_tree, answer, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])
    top_level_path_receiver_text(assignment_tree, answer.span).should eq("Left.answer()")

    nested_direct = top_level_path_receiver_parse("wrap(Left.answer())\n", "nested-direct-argument")
    nested_direct.status.should eq(AdamasV2::ParseStatus::Complete), nested_direct.issue.try(&.message)
    nested_direct_tree = nested_direct.tree.not_nil!
    wrapper = nested_direct_tree.resolve(nested_direct_tree.root)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    wrapper.name.should eq("wrap")
    wrapper.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    wrapper.children.size.should eq(1)
    nested_answer = nested_direct_tree.resolve(wrapper.children.first)
    top_level_path_receiver_assert_method_call(nested_direct_tree, nested_answer, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])

    nested_receiver = top_level_path_receiver_parse("Left.answer(Left.answer())\n", "nested-receiver-argument")
    nested_receiver.status.should eq(AdamasV2::ParseStatus::Complete), nested_receiver.issue.try(&.message)
    nested_receiver_tree = nested_receiver.tree.not_nil!
    outer_answer = nested_receiver_tree.resolve(nested_receiver_tree.root)
    top_level_path_receiver_assert_method_call(nested_receiver_tree, outer_answer, AdamasV2::CallForm::ReceiverParenthesized, ["Left"], 1)
    outer_answer.children.size.should eq(2)
    inner_answer = nested_receiver_tree.resolve(outer_answer.children.last)
    top_level_path_receiver_assert_method_call(nested_receiver_tree, inner_answer, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])
    outer_answer.span.start_byte.should be < inner_answer.span.start_byte

    grouped = top_level_path_receiver_parse("(Left.answer())\n", "grouped-call")
    grouped.status.should eq(AdamasV2::ParseStatus::Complete), grouped.issue.try(&.message)
    grouped_tree = grouped.tree.not_nil!
    group = grouped_tree.resolve(grouped_tree.root)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    group.children.size.should eq(1)
    grouped_answer = grouped_tree.resolve(group.children.first)
    top_level_path_receiver_assert_method_call(grouped_tree, grouped_answer, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])

    grouped_operand = top_level_path_receiver_parse("Left.answer() + (Left.answer())\n", "grouped-operator-operand")
    grouped_operand.status.should eq(AdamasV2::ParseStatus::Complete), grouped_operand.issue.try(&.message)
    grouped_operand_tree = grouped_operand.tree.not_nil!
    addition = grouped_operand_tree.resolve(grouped_operand_tree.root)
    addition.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    addition.name.should eq("+")
    addition.call_form.should eq(AdamasV2::CallForm::Operator)
    left_answer = grouped_operand_tree.resolve(addition.children.first)
    top_level_path_receiver_assert_method_call(grouped_operand_tree, left_answer, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])
    right_group = grouped_operand_tree.resolve(addition.children.last)
    right_group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    right_answer = grouped_operand_tree.resolve(right_group.children.first)
    top_level_path_receiver_assert_method_call(grouped_operand_tree, right_answer, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])
  end

  it "preserves Path receiver calls in control conditions and bodies" do
    if_condition = top_level_path_receiver_parse("if Left.answer()\n  1\nelse\n  2\nend\n", "if-condition")
    if_condition.status.should eq(AdamasV2::ParseStatus::Complete), if_condition.issue.try(&.message)
    if_condition_tree = if_condition.tree.not_nil!
    conditional = if_condition_tree.resolve(if_condition_tree.root)
    conditional.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    condition_call = if_condition_tree.resolve(conditional.children.first)
    top_level_path_receiver_assert_method_call(if_condition_tree, condition_call, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])

    if_body = top_level_path_receiver_parse("if true\n  Left.answer()\nelse\n  2\nend\n", "if-body")
    if_body.status.should eq(AdamasV2::ParseStatus::Complete), if_body.issue.try(&.message)
    if_body_tree = if_body.tree.not_nil!
    conditional_body = if_body_tree.resolve(if_body_tree.root)
    conditional_body.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    body_call = if_body_tree.resolve(conditional_body.children[1])
    top_level_path_receiver_assert_method_call(if_body_tree, body_call, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])

    while_condition = top_level_path_receiver_parse("while Left.answer()\n  1\nend\n", "while-condition")
    while_condition.status.should eq(AdamasV2::ParseStatus::Complete), while_condition.issue.try(&.message)
    while_condition_tree = while_condition.tree.not_nil!
    while_node = while_condition_tree.resolve(while_condition_tree.root)
    while_node.kind.should eq(AdamasV2::SyntaxNodeKind::While)
    condition_call = while_condition_tree.resolve(while_node.children.first)
    top_level_path_receiver_assert_method_call(while_condition_tree, condition_call, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])

    while_body = top_level_path_receiver_parse("while true\n  Left.answer()\nend\n", "while-body")
    while_body.status.should eq(AdamasV2::ParseStatus::Complete), while_body.issue.try(&.message)
    while_body_tree = while_body.tree.not_nil!
    while_body_node = while_body_tree.resolve(while_body_tree.root)
    while_body_node.kind.should eq(AdamasV2::SyntaxNodeKind::While)
    body_call = while_body_tree.resolve(while_body_node.children.last)
    top_level_path_receiver_assert_method_call(while_body_tree, body_call, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])
  end

  it "keeps operator-prefix Path calls as unary operands" do
    {"+Left.answer()\n" => "+", "-Left.answer()\n" => "-"}.each do |source, operator|
      result = top_level_path_receiver_parse(source, "unary-#{operator}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      unary = tree.resolve(tree.root)
      unary.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      unary.name.should eq(operator)
      unary.call_form.should eq(AdamasV2::CallForm::Operator)
      unary.children.size.should eq(1)
      answer = tree.resolve(unary.children.first)
      top_level_path_receiver_assert_method_call(tree, answer, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])
    end
  end

  it "preserves qualified, implicit, suffix, and special Path call shapes" do
    qualified = top_level_path_receiver_parse("Foo::Left.answer()\n", "qualified-owner-path")
    qualified.status.should eq(AdamasV2::ParseStatus::Complete), qualified.issue.try(&.message)
    qualified_tree = qualified.tree.not_nil!
    qualified_call = qualified_tree.resolve(qualified_tree.root)
    top_level_path_receiver_assert_method_call(qualified_tree, qualified_call, AdamasV2::CallForm::ReceiverParenthesized, ["Foo", "Left"])

    implicit = top_level_path_receiver_parse("Left.answer\n", "implicit-receiver")
    implicit.status.should eq(AdamasV2::ParseStatus::Complete), implicit.issue.try(&.message)
    implicit_tree = implicit.tree.not_nil!
    implicit_call = implicit_tree.resolve(implicit_tree.root)
    top_level_path_receiver_assert_method_call(implicit_tree, implicit_call, AdamasV2::CallForm::Receiver, ["Left"])
    top_level_path_receiver_text(implicit_tree, implicit_call.span).should eq("Left.answer")

    index = top_level_path_receiver_parse("Left.answer()[0]\n", "index-suffix")
    index.status.should eq(AdamasV2::ParseStatus::Complete), index.issue.try(&.message)
    index_tree = index.tree.not_nil!
    index_root = index_tree.resolve(index_tree.root)
    index_root.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    index_root.call_form.should eq(AdamasV2::CallForm::IndexRead)
    index_root.name.should eq("[]")
    indexed_call = index_tree.resolve(index_root.children.first)
    top_level_path_receiver_assert_method_call(index_tree, indexed_call, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])
    top_level_path_receiver_text(index_tree, index_root.span).should eq("Left.answer()[0]")

    instance_variable = top_level_path_receiver_parse("Left.answer().@value\n", "instance-variable-suffix")
    instance_variable.status.should eq(AdamasV2::ParseStatus::Complete), instance_variable.issue.try(&.message)
    instance_variable_tree = instance_variable.tree.not_nil!
    instance_variable_root = instance_variable_tree.resolve(instance_variable_tree.root)
    instance_variable_root.kind.should eq(AdamasV2::SyntaxNodeKind::ReadInstanceVar)
    instance_variable_root.name.should eq("@value")
    receiver_call = instance_variable_tree.resolve(instance_variable_root.children.first)
    top_level_path_receiver_assert_method_call(instance_variable_tree, receiver_call, AdamasV2::CallForm::ReceiverParenthesized, ["Left"])
    top_level_path_receiver_text(instance_variable_tree, instance_variable_root.span).should eq("Left.answer().@value")

    nil_predicate = top_level_path_receiver_parse("Left.nil?\n", "nil-predicate")
    nil_predicate.status.should eq(AdamasV2::ParseStatus::Complete), nil_predicate.issue.try(&.message)
    nil_tree = nil_predicate.tree.not_nil!
    nil_root = nil_tree.resolve(nil_tree.root)
    nil_root.kind.should eq(AdamasV2::SyntaxNodeKind::NilPredicate)
    nil_root.children.size.should eq(1)
    nil_receiver = nil_tree.resolve(nil_root.children.first)
    nil_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    nil_tree.resolve(nil_receiver.children.first).name.should eq("Left")
    top_level_path_receiver_text(nil_tree, nil_root.span).should eq("Left.nil?")

    nilable_cast = top_level_path_receiver_parse("Left.as?(Int32)\n", "nilable-cast")
    nilable_cast.status.should eq(AdamasV2::ParseStatus::Complete), nilable_cast.issue.try(&.message)
    cast_tree = nilable_cast.tree.not_nil!
    cast_root = cast_tree.resolve(cast_tree.root)
    cast_root.kind.should eq(AdamasV2::SyntaxNodeKind::NilableCast)
    cast_root.children.size.should eq(2)
    cast_receiver = cast_tree.resolve(cast_root.children.first)
    cast_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    cast_tree.resolve(cast_receiver.children.first).name.should eq("Left")
    target_type = cast_tree.resolve(cast_root.children.last)
    target_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    cast_tree.resolve(target_type.children.first).name.should eq("Int32")
    top_level_path_receiver_text(cast_tree, cast_root.span).should eq("Left.as?(Int32)")
  end

  it "parses an absolute constant path as a receiver without resolving its owner" do
    source = "::Demo::Counter.step(21)\n"
    result = top_level_path_receiver_parse(source, "absolute-owner-path")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.resolve(tree.root)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("step")
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.children.size.should eq(2)
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    receiver.path_is_absolute.should be_true
    receiver.children.map { |ref| tree.resolve(ref).name.not_nil! }.should eq(["Demo", "Counter"])
    top_level_path_receiver_text(tree, receiver.span).should eq("::Demo::Counter")
    top_level_path_receiver_text(tree, call.span).should eq("::Demo::Counter.step(21)")
    tree.resolve(call.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  end

  it "rejects incomplete leading absolute paths without publishing a tree" do
    {"::\n", "::Demo::\n", "::Demo::Counter.\n"}.each_with_index do |source, index|
      result = top_level_path_receiver_parse(source, "malformed-absolute-path-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected)
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "admits a positional argument on a top-level Path receiver call" do
    source = "Left.answer 1\n"
    result = top_level_path_receiver_parse(source, "top-level-path-receiver-command-argument")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.resolve(tree.root)
    top_level_path_receiver_assert_method_call(
      tree,
      call,
      AdamasV2::CallForm::ReceiverCommandArguments,
      ["Left"],
      expected_arguments: 1
    )
    top_level_path_receiver_text(tree, call.span).should eq("Left.answer 1")

    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    receiver.path_is_absolute.should be_false
    receiver.children.size.should eq(1)
    top_level_path_receiver_text(tree, receiver.span).should eq("Left")

    argument = tree.resolve(call.children.last)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    argument.value.should eq("1")
    top_level_path_receiver_text(tree, argument.span).should eq("1")
    has_binary_operator = tree.nodes.any? do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Operator
    end
    has_binary_operator.should be_false
  end

  it "admits a brace block on a top-level Path receiver call" do
    source = "Left.answer { 1 }\n"
    result = top_level_path_receiver_parse(source, "top-level-path-receiver-brace-block")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.resolve(tree.root)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    call.kind.call?.should be_true
    call.name.should eq("answer")
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    call.children.size.should eq(1)
    receiver = tree.resolve(call.children.first)
    receiver.kind.path?.should be_true
    tree.resolve(receiver.children.first).name.should eq("Left")
    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.children.size.should eq(1)
    value = tree.resolve(block.children.first)
    value.kind.number_literal?.should be_true
    top_level_path_receiver_text(tree, value.span).should eq("1")
    top_level_path_receiver_text(tree, call.span).should eq("Left.answer")
    top_level_path_receiver_text(tree, wrapper.span).should eq("Left.answer { 1 }")
  end

  it "attaches a do block to a top-level relative Path receiver call" do
    source = "Left.answer() do\n  1\nend\n"
    result = top_level_path_receiver_parse(source, "top-level-path-receiver-do-block")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    top_level_path_receiver_assert_method_call(
      tree,
      call,
      AdamasV2::CallForm::ReceiverParenthesized,
      ["Left"]
    )
    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.should be_empty
    block.children.size.should eq(1)
    value = tree.resolve(block.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    top_level_path_receiver_text(tree, value.span).should eq("1")
    block.end_span.should_not be_nil
    top_level_path_receiver_text(tree, block.end_span.not_nil!).should eq("end")
    wrapper.span.start_byte.should eq(call.span.start_byte)
    wrapper.span.end_byte.should eq(block.span.end_byte)
    top_level_path_receiver_text(tree, wrapper.span).should eq("Left.answer() do\n  1\nend")
  end

  it "publishes a source-owned shorthand on a top-level Path receiver call" do
    source = "Left.answer(&.positive?)\n"
    result = top_level_path_receiver_parse(source, "top-level-shorthand")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    call = tree.resolve(tree.root)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("answer")
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
    call.children.size.should eq(2)
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(receiver.children.first).name.should eq("Left")
    block = tree.resolve(call.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    block.children.size.should eq(1)
    marker = source.index("&.").not_nil!.to_i64
    block.span.start_byte.should eq(marker)
    top_level_path_receiver_text(tree, block.span).should eq("&.positive?")
    body = tree.resolve(block.children.first)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    body.name.should eq("positive?")
    placeholder = tree.resolve(body.children.first)
    placeholder.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    placeholder.span.start_byte.should eq(marker + 1)
    placeholder.span.end_byte.should eq(marker + 1)
  end

  it "does not publish a partial tree for a malformed parenthesized receiver call" do
    {"Left.answer(\n", "Left.answer("}.each_with_index do |source, index|
      result = top_level_path_receiver_parse(source, "malformed-call-#{index}")
      [AdamasV2::ParseStatus::Rejected, AdamasV2::ParseStatus::Unsupported].includes?(result.status).should be_true
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "fails closed in scalar and native lowering for an admitted owner call" do
    source = "Left.answer()\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("top-level-path-receiver-call", "mem://top-level-path-receiver-call/native", "root"),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision).parse
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.resolve(tree.root)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq("answer")

    lowering = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [call.ref], call.span)
    lowering.tree.should be_nil
    lowering.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    lowering.diagnostic.not_nil!.range.should eq(call.span)

    output = File.join(ENV["TMPDIR"], "top-level-path-receiver-call-native-#{Process.pid}")
    existed_before = File.exists?(output)
    existed_before.should be_false
    native = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path).compile(
      revision,
      output,
      "aarch64-apple-darwin25.6.0",
      "debug",
      true
    )
    native.success?.should be_false
    native.executable_path.should be_nil
    native.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
  ensure
    FileUtils.rm_rf(output) if output && !existed_before
  end
end
