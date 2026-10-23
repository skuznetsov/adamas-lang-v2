require "../spec_helper"

private def common_receiver_command_arguments_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-receiver-command-arguments", "mem://common-receiver-command-arguments/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_receiver_command_arguments_method(body : String) : String
  indented = body.split('\n').map { |line| "  #{line}" }.join("\n")
  "def probe\n#{indented}\nend\n"
end

private def common_receiver_command_arguments_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def common_receiver_command_arguments_complete(source : String, label : String) : AdamasV2::SyntaxTree
  result = common_receiver_command_arguments_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil, label
  result.tree.not_nil!
end

private def common_receiver_command_arguments_call(
  tree : AdamasV2::SyntaxTree,
  name : String,
) : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind.call? && node.name == name }.not_nil!
end

private def common_receiver_command_arguments_receiver_call(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call? && node.name == "wait" && node.call_form.try(&.to_s) == "ReceiverCommandArguments"
  end.not_nil!
end

private def common_receiver_command_arguments_assert_call_name_span(
  tree : AdamasV2::SyntaxTree,
  call : AdamasV2::SyntaxNode,
  expected : String,
) : Nil
  name_span = call.name_span.not_nil!
  observed = String.new(tree.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i])
  observed.should eq(expected)
end

describe "receiver command arguments in common expression grammar" do
  it "parses a root receiver command and preserves receiver and argument source" do
    source = "receiver.wait argument\n"
    tree = common_receiver_command_arguments_complete(source, "root-receiver")
    call = common_receiver_command_arguments_receiver_call(tree)

    call.children.size.should eq(2)
    common_receiver_command_arguments_text(tree, call).should eq("receiver.wait argument")
    common_receiver_command_arguments_assert_call_name_span(tree, call, "wait")
    receiver = tree.resolve(call.children[0])
    receiver.kind.call?.should be_true
    receiver.name.should eq("receiver")
    argument = tree.resolve(call.children[1])
    argument.kind.call?.should be_true
    argument.name.should eq("argument")
    common_receiver_command_arguments_text(tree, argument).should eq("argument")
  end

  it "admits a receiver command as an ordinary Proc body expression" do
    source = "->(input : Int32) { object.wait ready }\n"
    tree = common_receiver_command_arguments_complete(source, "proc-body-receiver-command")
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_literal.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::ProcLiteralBody)
    body.children.size.should eq(1)

    wait = tree.resolve(body.children.first)
    wait.kind.call?.should be_true
    wait.name.should eq("wait")
    wait.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    wait.children.size.should eq(2)
    common_receiver_command_arguments_text(tree, wait).should eq("object.wait ready")

    receiver = tree.resolve(wait.children.first)
    receiver.kind.call?.should be_true
    receiver.name.should eq("object")
    argument = tree.resolve(wait.children.last)
    argument.kind.call?.should be_true
    argument.name.should eq("ready")
  end

  it "parses method and dotted receivers without changing the command argument" do
    simple_source = common_receiver_command_arguments_method("receiver.wait argument")
    simple_tree = common_receiver_command_arguments_complete(simple_source, "method-receiver")
    simple_call = common_receiver_command_arguments_receiver_call(simple_tree)
    simple_call.children.size.should eq(2)
    simple_receiver = simple_tree.resolve(simple_call.children[0])
    simple_receiver.kind.call?.should be_true
    simple_receiver.name.should eq("receiver")
    simple_tree.resolve(simple_call.children[1]).name.should eq("argument")

    dotted_source = common_receiver_command_arguments_method("cv.value.wait argument")
    dotted_tree = common_receiver_command_arguments_complete(dotted_source, "dotted-receiver")
    dotted_call = common_receiver_command_arguments_receiver_call(dotted_tree)
    dotted_receiver = dotted_tree.resolve(dotted_call.children[0])
    dotted_receiver.kind.call?.should be_true
    dotted_receiver.name.should eq("value")
    dotted_tree.resolve(dotted_receiver.children.first).name.should eq("cv")
    dotted_tree.resolve(dotted_call.children[1]).name.should eq("argument")
  end

  it "retains ordered command arguments after a dotted receiver" do
    source = common_receiver_command_arguments_method("receiver.wait first, second")
    tree = common_receiver_command_arguments_complete(source, "two-arguments")
    call = common_receiver_command_arguments_receiver_call(tree)

    call.children.size.should eq(3)
    call.children[1..].map { |ref| tree.resolve(ref).name || "" }.should eq(["first", "second"])
    call.children[1..].map { |ref| common_receiver_command_arguments_text(tree, tree.resolve(ref)) }.should eq(["first", "second"])
  end

  it "keeps a nested bare command distinct from a receiver command" do
    source = common_receiver_command_arguments_method("consume wait argument")
    tree = common_receiver_command_arguments_complete(source, "nested-bare-command")
    consume = common_receiver_command_arguments_call(tree, "consume")
    consume.call_form.try(&.to_s).should eq("ImplicitArguments")
    consume.children.size.should eq(1)
    wait = tree.resolve(consume.children.first)
    wait.kind.call?.should be_true
    wait.name.should eq("wait")
    wait.call_form.try(&.to_s).should eq("ImplicitArguments")
    wait.children.size.should eq(1)
    tree.resolve(wait.children.first).name.should eq("argument")
  end

  it "keeps nested receiver command and parenthesized receiver forms separate" do
    command_source = common_receiver_command_arguments_method("consume receiver.wait argument")
    command_tree = common_receiver_command_arguments_complete(command_source, "nested-receiver-command")
    consume = common_receiver_command_arguments_call(command_tree, "consume")
    consume.children.size.should eq(1)
    command_wait = command_tree.resolve(consume.children.first)
    command_wait.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    command_tree.resolve(command_wait.children[1]).name.should eq("argument")

    direct_source = common_receiver_command_arguments_method("consume(receiver.wait(argument))")
    direct_tree = common_receiver_command_arguments_complete(direct_source, "nested-parenthesized-receiver")
    direct_consume = common_receiver_command_arguments_call(direct_tree, "consume")
    direct_consume.call_form.try(&.to_s).should eq("ParenthesizedDirect")
    direct_wait = direct_tree.resolve(direct_consume.children.first)
    direct_wait.name.should eq("wait")
    direct_wait.call_form.try(&.to_s).should eq("ReceiverParenthesized")
    direct_wait.children.size.should eq(2)
    direct_tree.resolve(direct_wait.children.last).name.should eq("argument")
  end

  it "uses receiver command arguments on an assignment RHS and publishes the later local read" do
    source = common_receiver_command_arguments_method("receiver_command_fresh = receiver.wait ready\nreceiver_command_fresh")
    tree = common_receiver_command_arguments_complete(source, "assignment-rhs")
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    tree.resolve(assignment.children.first).name.should eq("receiver_command_fresh")
    rhs = tree.resolve(assignment.children.last)
    rhs.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    tree.resolve(rhs.children.last).name.should eq("ready")
    later_read = tree.nodes.find do |node|
      node.kind.var? && node.name == "receiver_command_fresh" && node.span.start_byte > rhs.span.end_byte
    end.not_nil!
    common_receiver_command_arguments_text(tree, later_read).should eq("receiver_command_fresh")
  end

  it "does not let a local with the receiver method name suppress command arguments" do
    source = common_receiver_command_arguments_method("wait = 1\nreceiver.wait argument\nwait")
    tree = common_receiver_command_arguments_complete(source, "local-method-name")
    call = common_receiver_command_arguments_receiver_call(tree)
    call.children.size.should eq(2)
    tree.resolve(call.children.last).kind.call?.should be_true
    tree.resolve(call.children.last).name.should eq("argument")
    local_read = tree.nodes.find do |node|
      node.kind.var? && node.name == "wait" && node.span.start_byte > call.span.end_byte
    end.not_nil!
    common_receiver_command_arguments_text(tree, local_read).should eq("wait")
  end

  it "keeps an adjacent signed number as one command argument" do
    source = common_receiver_command_arguments_method("receiver.wait -1")
    tree = common_receiver_command_arguments_complete(source, "adjacent-negative-argument")
    call = common_receiver_command_arguments_receiver_call(tree)
    call.children.size.should eq(2)
    argument = tree.resolve(call.children.last)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    argument.value.should eq("-1")
    common_receiver_command_arguments_text(tree, argument).should eq("-1")
  end

  it "keeps a spaced minus as an operator on the zero-argument receiver call" do
    source = common_receiver_command_arguments_method("receiver.wait - 1")
    tree = common_receiver_command_arguments_complete(source, "spaced-minus-operator")
    minus = common_receiver_command_arguments_call(tree, "-")
    minus.call_form.try(&.to_s).should eq("Operator")
    minus.children.size.should eq(2)
    wait = tree.resolve(minus.children.first)
    wait.name.should eq("wait")
    wait.call_form.try(&.to_s).should eq("Receiver")
    wait.children.size.should eq(1)
    common_receiver_command_arguments_text(tree, wait).should eq("receiver.wait")
    number = tree.resolve(minus.children.last)
    number.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    common_receiver_command_arguments_text(tree, number).should eq("1")
  end

  it "keeps postfix if and unless outside the receiver command call" do
    if_source = common_receiver_command_arguments_method("receiver.wait argument if ready")
    if_tree = common_receiver_command_arguments_complete(if_source, "postfix-if")
    if_node = if_tree.nodes.find(&.kind.if?).not_nil!
    if_node.children.size.should eq(3)
    if_tree.resolve(if_node.children[0]).name.should eq("ready")
    if_call = if_tree.resolve(if_node.children[1])
    if_call.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    common_receiver_command_arguments_text(if_tree, if_call).should eq("receiver.wait argument")

    unless_source = common_receiver_command_arguments_method("receiver.wait argument unless ready")
    unless_tree = common_receiver_command_arguments_complete(unless_source, "postfix-unless")
    unless_node = unless_tree.nodes.find(&.kind.unless?).not_nil!
    unless_node.children.size.should eq(3)
    unless_tree.resolve(unless_node.children[0]).name.should eq("ready")
    unless_call = unless_tree.resolve(unless_node.children[1])
    unless_call.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    common_receiver_command_arguments_text(unless_tree, unless_call).should eq("receiver.wait argument")

    parenthesized_source = common_receiver_command_arguments_method("receiver.wait(argument) if ready")
    parenthesized_tree = common_receiver_command_arguments_complete(parenthesized_source, "parenthesized-postfix-if-control")
    parenthesized_if = parenthesized_tree.nodes.find(&.kind.if?).not_nil!
    parenthesized_call = parenthesized_tree.resolve(parenthesized_if.children[1])
    parenthesized_call.call_form.try(&.to_s).should eq("ReceiverParenthesized")
    common_receiver_command_arguments_text(parenthesized_tree, parenthesized_call).should eq("receiver.wait(argument)")

    parenthesized_unless_source = common_receiver_command_arguments_method("receiver.wait(argument) unless ready")
    parenthesized_unless_tree = common_receiver_command_arguments_complete(parenthesized_unless_source, "parenthesized-postfix-unless-control")
    parenthesized_unless = parenthesized_unless_tree.nodes.find(&.kind.unless?).not_nil!
    parenthesized_unless_call = parenthesized_unless_tree.resolve(parenthesized_unless.children[1])
    parenthesized_unless_call.call_form.try(&.to_s).should eq("ReceiverParenthesized")
    common_receiver_command_arguments_text(parenthesized_unless_tree, parenthesized_unless_call).should eq("receiver.wait(argument)")
  end

  it "keeps a no-argument receiver call on its existing form and refuses a trailing argument comma" do
    empty_source = common_receiver_command_arguments_method("receiver.wait")
    empty_tree = common_receiver_command_arguments_complete(empty_source, "no-argument-boundary")
    empty_call = common_receiver_command_arguments_call(empty_tree, "wait")
    empty_call.call_form.try(&.to_s).should eq("Receiver")
    empty_call.children.size.should eq(1)
    common_receiver_command_arguments_text(empty_tree, empty_call).should eq("receiver.wait")

    malformed_source = common_receiver_command_arguments_method("receiver.wait first,")
    malformed = common_receiver_command_arguments_parse(malformed_source, "missing-after-comma")
    malformed.status.should_not eq(AdamasV2::ParseStatus::Complete)
    malformed.tree.should be_nil
    malformed.root.should be_nil
    malformed.issue.should_not be_nil
  end

  it "attaches a direct brace block to the final bare command argument" do
    source = "def probe\n  receiver.wait argument { |item| item }\nend\n"
    tree = common_receiver_command_arguments_complete(source, "direct-command-brace")
    wait = common_receiver_command_arguments_receiver_call(tree)
    wait.children.size.should eq(2)
    argument_wrapper = tree.resolve(wait.children.last)
    argument_wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    argument_call = tree.resolve(argument_wrapper.children.first)
    argument_call.name.should eq("argument")
    common_receiver_command_arguments_text(tree, argument_wrapper).should eq("argument { |item| item }")
    block = tree.resolve(argument_wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["item"])
    wait.kind.call_with_block?.should be_false
  end

  it "attaches a direct do block to the receiver command" do
    source = "def probe\n  receiver.wait argument do |item|\n    item\n  end\nend\n"
    tree = common_receiver_command_arguments_complete(source, "direct-command-do")
    wrappers = tree.nodes.select(&.kind.call_with_block?)
    wrappers.size.should eq(1)
    wrapper = wrappers.first
    owner = tree.resolve(wrapper.children.first)
    owner.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    owner.name.should eq("wait")
    owner.children.size.should eq(2)
    tree.resolve(owner.children.last).kind.call_with_block?.should be_false
    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["item"])
  end

  it "attaches a receiver command do block after a transfer argument's consumed closer" do
    source = "def probe\n  receiver.wait 1 + break(2) do |item|\n    item\n  end\nend\n"
    tree = common_receiver_command_arguments_complete(source, "receiver-command-transfer-do")
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    owner = tree.resolve(wrapper.children.first)
    owner.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    owner.name.should eq("wait")
    owner.children.size.should eq(2)
    argument = tree.resolve(owner.children.last)
    argument.name.should eq("+")
    argument.children.size.should eq(2)
    transfer = tree.resolve(argument.children.last)
    transfer.kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    tree.revision.byte_at(owner.span.end_byte).should eq(')'.ord.to_u8)
    tree.resolve(wrapper.children.last).block_parameters.map(&.name).should eq(["item"])
  end

  it "attaches an implicit command do block after a transfer argument's consumed closer" do
    source = "def probe\n  consume 1 + break(2) do |item|\n    item\n  end\nend\n"
    tree = common_receiver_command_arguments_complete(source, "implicit-command-transfer-do")
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    owner = tree.resolve(wrapper.children.first)
    owner.name.should eq("consume")
    owner.call_form.try(&.to_s).should eq("ImplicitArguments")
    owner.children.size.should eq(1)
    argument = tree.resolve(owner.children.first)
    argument.name.should eq("+")
    argument.children.size.should eq(2)
    transfer = tree.resolve(argument.children.last)
    transfer.kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    tree.revision.byte_at(argument.span.end_byte).should eq(')'.ord.to_u8)
    tree.resolve(wrapper.children.last).block_parameters.map(&.name).should eq(["item"])
  end

  it "keeps a nested brace block on the final bare argument" do
    source = "def probe\n  consume receiver.wait argument { |item| item }\nend\n"
    tree = common_receiver_command_arguments_complete(source, "nested-command-brace")
    consume = common_receiver_command_arguments_call(tree, "consume")
    consume.kind.call_with_block?.should be_false
    consume.children.size.should eq(1)
    wait = tree.resolve(consume.children.first)
    wait.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    argument_wrapper = tree.resolve(wait.children.last)
    argument_wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    tree.resolve(argument_wrapper.children.first).name.should eq("argument")
    tree.resolve(argument_wrapper.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Block)
  end

  it "keeps a nested do block on the outer bare command" do
    source = "def probe\n  consume receiver.wait argument do |item|\n    item\n  end\nend\n"
    tree = common_receiver_command_arguments_complete(source, "nested-command-do")
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    owner = tree.resolve(wrapper.children.first)
    owner.name.should eq("consume")
    owner.call_form.try(&.to_s).should eq("ImplicitArguments")
    owner.children.size.should eq(1)
    wait = tree.resolve(owner.children.first)
    wait.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    tree.resolve(wrapper.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Block)
  end

  it "keeps parenthesized receiver block controls attached to their outer calls" do
    direct_source = "def probe\n  receiver.wait(argument) { |item| item }\nend\n"
    direct_tree = common_receiver_command_arguments_complete(direct_source, "parenthesized-receiver-brace")
    direct_wrapper = direct_tree.nodes.find(&.kind.call_with_block?).not_nil!
    direct_owner = direct_tree.resolve(direct_wrapper.children.first)
    direct_owner.call_form.try(&.to_s).should eq("ReceiverParenthesized")
    direct_tree.resolve(direct_wrapper.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Block)

    direct_do_source = "def probe\n  receiver.wait(argument) do |item|\n    item\n  end\nend\n"
    direct_do_tree = common_receiver_command_arguments_complete(direct_do_source, "parenthesized-receiver-do")
    direct_do_wrapper = direct_do_tree.nodes.find(&.kind.call_with_block?).not_nil!
    direct_do_owner = direct_do_tree.resolve(direct_do_wrapper.children.first)
    direct_do_owner.call_form.try(&.to_s).should eq("ReceiverParenthesized")
    direct_do_tree.resolve(direct_do_wrapper.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Block)

    nested_brace_source = "def probe\n  consume(receiver.wait(argument)) { |item| item }\nend\n"
    nested_brace_tree = common_receiver_command_arguments_complete(nested_brace_source, "nested-parenthesized-receiver-brace")
    nested_brace_wrapper = nested_brace_tree.nodes.find(&.kind.call_with_block?).not_nil!
    nested_brace_owner = nested_brace_tree.resolve(nested_brace_wrapper.children.first)
    nested_brace_owner.name.should eq("consume")
    nested_brace_owner.call_form.try(&.to_s).should eq("ParenthesizedDirect")
    nested_brace_wait = nested_brace_tree.resolve(nested_brace_owner.children.first)
    nested_brace_wait.call_form.try(&.to_s).should eq("ReceiverParenthesized")
    nested_brace_tree.resolve(nested_brace_wrapper.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Block)

    nested_source = "def probe\n  consume(receiver.wait(argument)) do |item|\n    item\n  end\nend\n"
    nested_tree = common_receiver_command_arguments_complete(nested_source, "nested-parenthesized-receiver-do")
    nested_wrapper = nested_tree.nodes.find(&.kind.call_with_block?).not_nil!
    nested_owner = nested_tree.resolve(nested_wrapper.children.first)
    nested_owner.name.should eq("consume")
    nested_owner.call_form.try(&.to_s).should eq("ParenthesizedDirect")
    nested_wait = nested_tree.resolve(nested_owner.children.first)
    nested_wait.call_form.try(&.to_s).should eq("ReceiverParenthesized")
    nested_tree.resolve(nested_wrapper.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Block)
  end
end
