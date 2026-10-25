require "../spec_helper"

private def common_pointerof_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-pointerof-expression", "mem://common-pointerof-expression/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_pointerof_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def common_pointerof_complete(source : String, label : String) : AdamasV2::SyntaxTree
  result = common_pointerof_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil, label
  result.tree.not_nil!
end

private def common_pointerof_node(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  matches = tree.nodes.select { |node| node.kind.to_s == "PointerOf" }
  matches.size.should eq(1), "expected exactly one PointerOf syntax node"
  matches.first
end

private def common_pointerof_assert_one_operand(
  tree : AdamasV2::SyntaxTree,
  pointer : AdamasV2::SyntaxNode,
  expected_pointer_text : String,
  expected_operand_text : String,
) : AdamasV2::SyntaxNode
  pointer.children.size.should eq(1)
  common_pointerof_text(tree, pointer).should eq(expected_pointer_text)
  operand = tree.resolve(pointer.children.first)
  common_pointerof_text(tree, operand).should eq(expected_operand_text)
  operand
end

private def common_pointerof_expect_rejected(source : String, label : String) : Nil
  result = common_pointerof_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil, label
  result.issue.should_not be_nil, label
end

private def common_pointerof_expect_unsupported(source : String, label : String) : Nil
  result = common_pointerof_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil, label
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
end

describe "PointerOf as a shared expression" do
  it "preserves a literal operand and exact pointer/operand spans" do
    source = "pointerof(1)\n"
    tree = common_pointerof_complete(source, "root-number")
    pointer = common_pointerof_node(tree)
    operand = common_pointerof_assert_one_operand(tree, pointer, "pointerof(1)", "1")

    pointer.span.start_byte.should eq(0_i64)
    pointer.span.end_byte.should eq("pointerof(1)".bytesize.to_i64)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    operand.value.should eq("1")
  end

  it "uses the published local binding for a root pointer operand" do
    source = "pointer_local = 1\npointerof(pointer_local)\n"
    tree = common_pointerof_complete(source, "root-assigned-local")
    pointer = common_pointerof_node(tree)
    operand = common_pointerof_assert_one_operand(tree, pointer, "pointerof(pointer_local)", "pointer_local")
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  end

  it "keeps a method parameter operand as Var and an unbound name as Call" do
    bound_source = "class PointerProbe\n  def value(pointer_input : Int32)\n    pointerof(pointer_input)\n  end\nend\n"
    bound_tree = common_pointerof_complete(bound_source, "method-bound-local")
    bound_pointer = common_pointerof_node(bound_tree)
    bound_operand = common_pointerof_assert_one_operand(bound_tree, bound_pointer, "pointerof(pointer_input)", "pointer_input")
    bound_operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var)

    unbound_source = "class PointerProbe\n  def value\n    pointerof(missing_pointer)\n  end\nend\n"
    unbound_tree = common_pointerof_complete(unbound_source, "method-unbound-name")
    unbound_pointer = common_pointerof_node(unbound_tree)
    unbound_operand = common_pointerof_assert_one_operand(unbound_tree, unbound_pointer, "pointerof(missing_pointer)", "missing_pointer")
    unbound_operand.kind.call?.should be_true
    unbound_operand.name.should eq("missing_pointer")
  end

  it "supports instance variable, class variable and constant path operands" do
    instance_source = "class PointerProbe\n  def value\n    pointerof(@pointer_value)\n  end\nend\n"
    instance_tree = common_pointerof_complete(instance_source, "instance-variable")
    instance_operand = common_pointerof_assert_one_operand(
      instance_tree,
      common_pointerof_node(instance_tree),
      "pointerof(@pointer_value)",
      "@pointer_value"
    )
    instance_operand.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)

    class_source = "class PointerProbe\n  @@pointer_value = 1\n  def value\n    pointerof(@@pointer_value)\n  end\nend\n"
    class_tree = common_pointerof_complete(class_source, "class-variable")
    class_operand = common_pointerof_assert_one_operand(
      class_tree,
      common_pointerof_node(class_tree),
      "pointerof(@@pointer_value)",
      "@@pointer_value"
    )
    class_operand.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)

    constant_source = "pointerof(PointerValue)\n"
    constant_tree = common_pointerof_complete(constant_source, "constant-path")
    constant_operand = common_pointerof_assert_one_operand(
      constant_tree,
      common_pointerof_node(constant_tree),
      "pointerof(PointerValue)",
      "PointerValue"
    )
    constant_operand.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "retains the full binary expression as its single operand" do
    source = "class PointerProbe\n  def value(pointer_input : Int32)\n    pointerof(pointer_input + 1)\n  end\nend\n"
    tree = common_pointerof_complete(source, "binary-operand")
    pointer = common_pointerof_node(tree)
    operand = common_pointerof_assert_one_operand(tree, pointer, "pointerof(pointer_input + 1)", "pointer_input + 1")
    operand.kind.call?.should be_true
    operand.name.should eq("+")
    operand.call_form.try(&.to_s).should eq("Operator")
    operand.children.size.should eq(2)
    tree.resolve(operand.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    tree.resolve(operand.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  end

  it "preserves a multiline operand boundary without swallowing the next statement" do
    source = "class PointerProbe\n  def value\n    pointerof(\n      missing_pointer\n    )\n    1\n  end\nend\n"
    tree = common_pointerof_complete(source, "multiline-operand")
    pointer = common_pointerof_node(tree)
    operand = common_pointerof_assert_one_operand(
      tree,
      pointer,
      "pointerof(\n      missing_pointer\n    )",
      "missing_pointer"
    )
    operand.kind.call?.should be_true
    later_number = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::NumberLiteral && node.span.start_byte > pointer.span.end_byte
    end.not_nil!
    common_pointerof_text(tree, later_number).should eq("1")
  end

  it "composes with receiver-command and parenthesized calls as an operand" do
    command_source = "class PointerProbe\n  def value\n    pointerof(receiver.wait ready)\n  end\nend\n"
    command_tree = common_pointerof_complete(command_source, "receiver-command-operand")
    command_pointer = common_pointerof_node(command_tree)
    command = common_pointerof_assert_one_operand(
      command_tree,
      command_pointer,
      "pointerof(receiver.wait ready)",
      "receiver.wait ready"
    )
    command.kind.call?.should be_true
    command.name.should eq("wait")
    command.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    command_tree.resolve(command.children[1]).name.should eq("ready")

    parenthesized_source = "class PointerProbe\n  def value\n    pointerof(receiver.wait(ready))\n  end\nend\n"
    parenthesized_tree = common_pointerof_complete(parenthesized_source, "parenthesized-call-operand")
    parenthesized_pointer = common_pointerof_node(parenthesized_tree)
    call = common_pointerof_assert_one_operand(
      parenthesized_tree,
      parenthesized_pointer,
      "pointerof(receiver.wait(ready))",
      "receiver.wait(ready)"
    )
    call.kind.call?.should be_true
    call.call_form.try(&.to_s).should eq("ReceiverParenthesized")
    parenthesized_tree.resolve(call.children.last).name.should eq("ready")
  end

  it "parses the MutexWitness receiver-command PointerOf argument with source ownership" do
    source = "class MutexWitness\n  def run\n    cv.value.wait pointerof(@mu)\n  end\nend\n"
    tree = common_pointerof_complete(source, "mutex-witness-receiver-command-argument")
    pointer = common_pointerof_node(tree)
    wait = tree.nodes.find do |node|
      node.kind.call? && node.name == "wait" && node.call_form.try(&.to_s) == "ReceiverCommandArguments"
    end.not_nil!

    wait.children.size.should eq(2)
    common_pointerof_text(tree, wait).should eq("cv.value.wait pointerof(@mu)")
    receiver = tree.resolve(wait.children.first)
    receiver.kind.call?.should be_true
    receiver.name.should eq("value")
    common_pointerof_text(tree, receiver).should eq("cv.value")

    wait_pointer = tree.resolve(wait.children.last)
    wait_pointer.kind.to_s.should eq("PointerOf")
    common_pointerof_text(tree, wait_pointer).should eq("pointerof(@mu)")
    wait_pointer.span.start_byte.should eq(47_i64)
    wait_pointer.span.end_byte.should eq(61_i64)
    wait_pointer.children.size.should eq(1)
    instance_variable = tree.resolve(wait_pointer.children.first)
    instance_variable.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    instance_variable.name.should eq("@mu")
    common_pointerof_text(tree, instance_variable).should eq("@mu")
    instance_variable.span.start_byte.should eq(57_i64)
    instance_variable.span.end_byte.should eq(60_i64)
  end

  it "keeps an ordinary parenthesized receiver call as an accepted control" do
    source = "receiver.wait(ready)\n"
    tree = common_pointerof_complete(source, "ordinary-parenthesized-call-control")
    wait = tree.nodes.find do |node|
      node.kind.call? && node.name == "wait" && node.call_form.try(&.to_s) == "ReceiverParenthesized"
    end.not_nil!

    wait.children.size.should eq(2)
    common_pointerof_text(tree, wait).should eq("receiver.wait(ready)")
    tree.resolve(wait.children.first).name.should eq("receiver")
    tree.resolve(wait.children.last).name.should eq("ready")
  end

  it "works as a bare or parenthesized ordinary call argument" do
    bare_source = "consume pointerof(value)\n"
    bare_tree = common_pointerof_complete(bare_source, "bare-command-argument")
    consume = bare_tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    consume.call_form.try(&.to_s).should eq("ImplicitArguments")
    consume.children.size.should eq(1)
    pointer = bare_tree.resolve(consume.children.first)
    pointer.kind.to_s.should eq("PointerOf")
    pointer.children.size.should eq(1)
    bare_tree.resolve(pointer.children.first).name.should eq("value")

    parenthesized_source = "consume(pointerof(value))\n"
    parenthesized_tree = common_pointerof_complete(parenthesized_source, "parenthesized-argument")
    parenthesized_consume = parenthesized_tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    parenthesized_consume.call_form.try(&.to_s).should eq("ParenthesizedDirect")
    parenthesized_consume.children.size.should eq(1)
    parenthesized_tree.resolve(parenthesized_consume.children.first).kind.to_s.should eq("PointerOf")
  end

  it "publishes the local assignment from an assignment-RHS pointer expression" do
    source = "class PointerProbe\n  def value\n    pointer_result = pointerof(value)\n    pointer_result\n  end\nend\n"
    tree = common_pointerof_complete(source, "assignment-rhs")
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    rhs = tree.resolve(assignment.children.last)
    rhs.kind.to_s.should eq("PointerOf")
    rhs.children.size.should eq(1)
    tree.resolve(rhs.children.first).name.should eq("value")
    later_read = tree.nodes.find do |node|
      node.kind.var? && node.name == "pointer_result" && node.span.start_byte > rhs.span.end_byte
    end.not_nil!
    common_pointerof_text(tree, later_read).should eq("pointer_result")
  end

  it "allows a direct assignment operand and replays its local binding" do
    source = "pointerof(pointer_result = 1)\npointerof(pointer_result)\n"
    tree = common_pointerof_complete(source, "direct-assignment-operand-binding")
    pointers = tree.nodes.select(&.kind.pointer_of?).sort_by(&.span.start_byte)
    pointers.size.should eq(2)

    assignment = tree.resolve(pointers.first.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("pointer_result")
    tree.resolve(assignment.children.last).value.should eq("1")

    later_operand = tree.resolve(pointers.last.children.first)
    later_operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    later_operand.name.should eq("pointer_result")
    common_pointerof_text(tree, later_operand).should eq("pointer_result")
  end

  it "keeps grouping around an assignment operand and accepts bound OpAssign" do
    grouped_source = "pointerof((grouped_pointer = 2))\n"
    grouped_tree = common_pointerof_complete(grouped_source, "grouped-assignment-operand")
    grouped_pointer = common_pointerof_node(grouped_tree)
    grouped_operand = common_pointerof_assert_one_operand(
      grouped_tree,
      grouped_pointer,
      "pointerof((grouped_pointer = 2))",
      "(grouped_pointer = 2)"
    )
    grouped_operand.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped_assignment = grouped_tree.resolve(grouped_operand.children.first)
    grouped_assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    grouped_tree.resolve(grouped_assignment.children.first).name.should eq("grouped_pointer")

    op_source = "bound_pointer = 0\npointerof(bound_pointer += 1)\n"
    op_tree = common_pointerof_complete(op_source, "bound-opassign-operand")
    op_pointer = common_pointerof_node(op_tree)
    op_operand = common_pointerof_assert_one_operand(
      op_tree,
      op_pointer,
      "pointerof(bound_pointer += 1)",
      "bound_pointer += 1"
    )
    op_operand.kind.should eq(AdamasV2::SyntaxNodeKind::OpAssign)
    op_tree.resolve(op_operand.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    op_tree.resolve(op_operand.children.first).name.should eq("bound_pointer")
  end

  it "keeps multiple assignment outside PointerOf's single-operand corridor" do
    result = common_pointerof_parse("pointerof(first, second = 1, 2)\n", "multi-assignment-operand")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedRightParen)
  end

  it "uses a typed Proc parameter as the ordinary body operand" do
    source = "->(pointer_input : Int32) { pointerof(pointer_input) }\n"
    tree = common_pointerof_complete(source, "typed-proc-body")
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_literal.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::ProcLiteralBody)
    body.children.size.should eq(1)
    pointer = tree.resolve(body.children.first)
    pointer.kind.to_s.should eq("PointerOf")
    pointer.children.size.should eq(1)
    operand = tree.resolve(pointer.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    operand.name.should eq("pointer_input")
  end

  it "keeps the operand's attached brace block under the call, inside PointerOf" do
    source = "class PointerProbe\n  def value\n    pointerof(receiver.wait(ready) { item })\n  end\nend\n"
    tree = common_pointerof_complete(source, "brace-block-operand")
    pointer = common_pointerof_node(tree)
    call_with_block = common_pointerof_assert_one_operand(
      tree,
      pointer,
      "pointerof(receiver.wait(ready) { item })",
      "receiver.wait(ready) { item }"
    )
    call_with_block.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call_with_block.children.size.should eq(2)
    call = tree.resolve(call_with_block.children.first)
    call.kind.call?.should be_true
    call.name.should eq("wait")
    block = tree.resolve(call_with_block.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq([] of String)
  end

  it "composes PointerOf with a command do block and preserves the brace-argument boundary" do
    source = "pointerof(consume 1 do\n  2\nend)\n"
    tree = common_pointerof_complete(source, "command-call-do-block")
    pointer = common_pointerof_node(tree)
    wrapper = common_pointerof_assert_one_operand(
      tree,
      pointer,
      "pointerof(consume 1 do\n  2\nend)",
      "consume 1 do\n  2\nend"
    )

    pointer.span.start_byte.should eq(0_i64)
    pointer.span.end_byte.should eq(31_i64)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    wrapper.children.size.should eq(2)
    wrapper.span.start_byte.should eq(10_i64)
    wrapper.span.end_byte.should eq(pointer.span.end_byte - 1)

    call = tree.resolve(wrapper.children.first)
    call.kind.call?.should be_true
    call.name.should eq("consume")
    call.call_form.try(&.to_s).should eq("ImplicitArguments")
    call.children.size.should eq(1)
    common_pointerof_text(tree, call).should eq("consume 1")
    argument = tree.resolve(call.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    argument.value.should eq("1")
    common_pointerof_text(tree, argument).should eq("1")

    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    common_pointerof_text(tree, block).should eq("do\n  2\nend")
    block.span.start_byte.should eq(call.span.end_byte + 1)
    block.span.end_byte.should eq(wrapper.span.end_byte)
    block.block_parameters.map(&.name).should eq([] of String)
    block.children.size.should eq(1)
    body_value = tree.resolve(block.children.first)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    body_value.value.should eq("2")
    common_pointerof_text(tree, body_value).should eq("2")

    common_pointerof_expect_unsupported("consume 1 { 2 }\n", "command-brace-call-argument")
    common_pointerof_expect_unsupported(
      "pointerof(consume 1 { 2 })\n",
      "pointerof-command-brace-call-argument"
    )
  end

  it "distinguishes PointerOf in a transfer payload from a transfer in its operand" do
    transfer_payload_source = "while true\n  break pointerof(value)\nend\n"
    transfer_payload_tree = common_pointerof_complete(transfer_payload_source, "pointerof-transfer-payload")
    break_node = transfer_payload_tree.nodes.find(&.kind.break?).not_nil!
    break_node.children.size.should eq(1)
    transfer_pointer = transfer_payload_tree.resolve(break_node.children.first)
    transfer_pointer.kind.to_s.should eq("PointerOf")
    transfer_pointer.children.size.should eq(1)
    transfer_payload_tree.resolve(transfer_pointer.children.first).name.should eq("value")

    pointer_operand_source = "while true\n  pointerof(break value)\nend\n"
    pointer_operand_tree = common_pointerof_complete(pointer_operand_source, "transfer-pointerof-operand")
    pointer = common_pointerof_node(pointer_operand_tree)
    pointer_operand = common_pointerof_assert_one_operand(
      pointer_operand_tree,
      pointer,
      "pointerof(break value)",
      "break value"
    )
    pointer_operand.kind.break?.should be_true
    pointer_operand.children.size.should eq(1)
    pointer_operand_tree.resolve(pointer_operand.children.first).name.should eq("value")
  end

  it "admits Return and positional Yield as PointerOf operands" do
    return_inside_source = "class PointerProbe\n  def value\n    pointerof(return value)\n  end\nend\n"
    return_inside_tree = common_pointerof_complete(return_inside_source, "return-inside-pointerof")
    return_pointer = common_pointerof_node(return_inside_tree)
    return_node = common_pointerof_assert_one_operand(
      return_inside_tree,
      return_pointer,
      "pointerof(return value)",
      "return value"
    )
    return_node.kind.return?.should be_true
    return_node.children.size.should eq(1)
    return_value_call = return_inside_tree.resolve(return_node.children.first)
    return_value_call.kind.call?.should be_true
    return_value_call.name.should eq("value")
    return_value_call.children.should be_empty

    pointer_start = "class PointerProbe\n  def value\n    ".bytesize.to_i64
    return_start = pointer_start + "pointerof(".bytesize.to_i64
    call_start = return_start + "return ".bytesize.to_i64
    return_pointer.span.start_byte.should eq(pointer_start)
    return_pointer.span.end_byte.should eq(pointer_start + "pointerof(return value)".bytesize.to_i64)
    return_node.span.start_byte.should eq(return_start)
    return_node.span.end_byte.should eq(return_start + "return value".bytesize.to_i64)
    return_value_call.span.start_byte.should eq(call_start)
    return_value_call.span.end_byte.should eq(call_start + "value".bytesize.to_i64)

    yield_inside_source = "class PointerProbe\n  def value\n    pointerof(yield value)\n  end\nend\n"
    yield_inside_tree = common_pointerof_complete(yield_inside_source, "yield-inside-pointerof")
    yield_pointer = common_pointerof_node(yield_inside_tree)
    yield_node = common_pointerof_assert_one_operand(
      yield_inside_tree,
      yield_pointer,
      "pointerof(yield value)",
      "yield value"
    )
    yield_node.kind.yield?.should be_true
    yield_header = yield_node.header_span.not_nil!
    yield_header_text = String.new(
      yield_inside_tree.revision.bytes[yield_header.start_byte.to_i...yield_header.end_byte.to_i]
    )
    yield_header_text.should eq("yield")
    yield_node.end_span.should be_nil
    yield_node.children.size.should eq(1)
    yield_value = yield_inside_tree.resolve(yield_node.children.first)
    yield_value.kind.call?.should be_true
    yield_value.name.should eq("value")
    yield_inside_tree.nodes.count(&.kind.yield?).should eq(1)
    common_pointerof_text(yield_inside_tree, yield_node).should eq("yield value")
    common_pointerof_text(yield_inside_tree, yield_value).should eq("value")

    nonadjacent_parentheses_source = "class PointerProbe\n  def value\n    pointerof(yield (value))\n  end\nend\n"
    nonadjacent_parentheses_tree = common_pointerof_complete(
      nonadjacent_parentheses_source,
      "nonadjacent-yield-parentheses-inside-pointerof"
    )
    nonadjacent_pointer = common_pointerof_node(nonadjacent_parentheses_tree)
    grouped_yield = common_pointerof_assert_one_operand(
      nonadjacent_parentheses_tree,
      nonadjacent_pointer,
      "pointerof(yield (value))",
      "yield (value)"
    )
    grouped_yield.kind.yield?.should be_true
    grouped_yield.children.size.should eq(1)
    grouped_value = nonadjacent_parentheses_tree.resolve(grouped_yield.children.first)
    grouped_value.kind.expressions_paren?.should be_true
    common_pointerof_text(nonadjacent_parentheses_tree, grouped_value).should eq("(value)")
    grouped_value.children.size.should eq(1)
    nonadjacent_parentheses_tree.resolve(grouped_value.children.first).name.should eq("value")

    nested_command_source = "class PointerProbe\n  def value\n    pointerof(yield pointerof(value))\n  end\nend\n"
    nested_command_tree = common_pointerof_complete(
      nested_command_source,
      "nested-command-yield-inside-pointerof"
    )
    nested_pointers = nested_command_tree.nodes.select { |node| node.kind.to_s == "PointerOf" }
    nested_pointers.size.should eq(2)
    outer_pointer = nested_pointers.find do |node|
      common_pointerof_text(nested_command_tree, node) == "pointerof(yield pointerof(value))"
    end.not_nil!
    outer_pointer.children.size.should eq(1)
    nested_yield = nested_command_tree.resolve(outer_pointer.children.first)
    nested_yield.kind.yield?.should be_true
    nested_yield.children.size.should eq(1)
    inner_pointer = nested_command_tree.resolve(nested_yield.children.first)
    inner_pointer.kind.to_s.should eq("PointerOf")
    common_pointerof_text(nested_command_tree, inner_pointer).should eq("pointerof(value)")
    inner_pointer.children.size.should eq(1)
    nested_value = nested_command_tree.resolve(inner_pointer.children.first)
    nested_value.kind.call?.should be_true
    nested_value.name.should eq("value")

    return_payload_source = "class PointerProbe\n  def value\n    return pointerof(value)\n  end\nend\n"
    return_payload_tree = common_pointerof_complete(return_payload_source, "pointerof-in-return-payload")
    return_node = return_payload_tree.nodes.find(&.kind.return?).not_nil!
    return_node.children.size.should eq(1)
    return_payload_tree.resolve(return_node.children.first).kind.to_s.should eq("PointerOf")

    yield_payload_source = "class PointerProbe\n  def value\n    yield pointerof(value)\n  end\nend\n"
    yield_payload_tree = common_pointerof_complete(yield_payload_source, "pointerof-in-yield-payload")
    yield_payload = yield_payload_tree.nodes.find(&.kind.yield?).not_nil!
    yield_payload.children.size.should eq(1)
    payload_pointer = yield_payload_tree.resolve(yield_payload.children.first)
    payload_pointer.kind.to_s.should eq("PointerOf")
    common_pointerof_text(yield_payload_tree, payload_pointer).should eq("pointerof(value)")
    payload_pointer.children.size.should eq(1)
    payload_value = yield_payload_tree.resolve(payload_pointer.children.first)
    payload_value.kind.call?.should be_true
    payload_value.name.should eq("value")
  end

  it "rejects immediate self and accepts grouped self values" do
    common_pointerof_expect_rejected("pointerof(self)\n", "immediate-self")

    pointer_source = "pointerof((self))\n"
    pointer_tree = common_pointerof_complete(pointer_source, "grouped-self-pointer-operand")
    pointer = common_pointerof_node(pointer_tree)
    group = common_pointerof_assert_one_operand(
      pointer_tree,
      pointer,
      "pointerof((self))",
      "(self)"
    )
    # Pin represents this grouping as Expressions; the candidate keeps its
    # existing ExpressionsParen node. The assertion is about the source-owned
    # Var(self) under that group, not full-tree wire equality.
    group.kind.to_s.should eq("ExpressionsParen")
    group.children.size.should eq(1)
    pointer_self = pointer_tree.resolve(group.children.first)
    pointer_self.kind.var?.should be_true
    pointer_self.name.should eq("self")
    common_pointerof_text(pointer_tree, pointer_self).should eq("self")
    pointer_self.span.start_byte.should eq("pointerof((".bytesize.to_i64)
    pointer_self.span.end_byte.should eq("pointerof((self".bytesize.to_i64)

    standalone_source = "(self)\n"
    standalone_tree = common_pointerof_complete(standalone_source, "grouped-self-value")
    standalone_group = standalone_tree.nodes.find { |node| node.kind.to_s == "ExpressionsParen" }.not_nil!
    common_pointerof_text(standalone_tree, standalone_group).should eq("(self)")
    standalone_group.span.start_byte.should eq(0_i64)
    standalone_group.span.end_byte.should eq("(self)".bytesize.to_i64)
    standalone_group.children.size.should eq(1)
    standalone_self = standalone_tree.resolve(standalone_group.children.first)
    standalone_self.kind.var?.should be_true
    standalone_self.name.should eq("self")
    common_pointerof_text(standalone_tree, standalone_self).should eq("self")
    standalone_self.span.start_byte.should eq(1_i64)
    standalone_self.span.end_byte.should eq(5_i64)
  end

  it "rejects missing parentheses, missing close, extra operands and a newline before the opener" do
    [
      {"pointerof value\n", "missing-parentheses"},
      {"pointerof(value\n", "missing-close"},
      {"pointerof(first, second)\n", "extra-operand"},
      {"pointerof\n(value)\n", "newline-before-opener"},
    ].each do |source, label|
      common_pointerof_expect_rejected(source, label)
    end
  end
end
