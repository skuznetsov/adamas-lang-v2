require "spec"
require "../spec_helper"

private def adamas_try_prefix_parse(
  source : String,
  profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("adamas-try-prefix-spec", "mem://adamas-try-prefix-spec", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def adamas_try_prefix_complete!(source : String) : AdamasV2::ParseResult
  result = adamas_try_prefix_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result.issue.should be_nil
  result
end

private def adamas_try_prefix_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def adamas_try_prefix_node(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  node = tree.resolve(tree.root)
  node.kind.try_propagation?.should be_true
  node
end

private def adamas_try_prefix_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select(&.kind.try_propagation?)
end

private def adamas_try_prefix_assert_span(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
  expected : String,
) : Nil
  node.kind.try_propagation?.should be_true
  node.children.size.should eq(1)
  source = String.new(tree.revision.bytes)
  expected_start = source.byte_index(expected).not_nil!.to_i64
  node.span.start_byte.should eq(expected_start)
  node.span.end_byte.should eq(node.span.start_byte + expected.bytesize.to_i64)
  adamas_try_prefix_text(tree, node).should eq(expected)
end

private def adamas_try_prefix_binding(tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef) : String
  node = tree.resolve(ref)
  if node.kind.expressions_paren?
    node.children.size.should eq(1)
    return adamas_try_prefix_binding(tree, node.children.first)
  end

  children = node.children.map { |child| adamas_try_prefix_binding(tree, child) }.join(",")
  "#{node.kind}:#{node.name}:#{node.value}:#{node.call_form}[#{children}]"
end

private def adamas_try_prefix_single_expression(
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
) : AdamasV2::SyntaxNode
  node = tree.resolve(ref)
  while node.kind.expressions? && node.children.size == 1
    node = tree.resolve(node.children.first)
  end
  node
end

describe "Experimental Adamas try propagation prefix syntax" do
  it "gives spaced and parenthesized prefixes one operand with equivalent inner bindings" do
    spaced_source = "def sample(bytes)\n  try read_header(bytes)\nend\n"
    spaced = adamas_try_prefix_complete!(spaced_source)
    spaced_tree = spaced.tree.not_nil!
    spaced_prefixes = adamas_try_prefix_nodes(spaced_tree)
    spaced_prefixes.size.should eq(1)
    spaced_prefix = spaced_prefixes.first
    adamas_try_prefix_assert_span(spaced_tree, spaced_prefix, "try read_header(bytes)")
    spaced_call = spaced_tree.resolve(spaced_prefix.children.first)
    spaced_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    spaced_call.name.should eq("read_header")
    spaced_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    spaced_call.children.size.should eq(1)
    spaced_argument = spaced_tree.resolve(spaced_call.children.first)
    spaced_argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    spaced_argument.name.should eq("bytes")

    grouped_source = "def sample(bytes)\n  try(read_header(bytes))\nend\n"
    grouped = adamas_try_prefix_complete!(grouped_source)
    grouped_tree = grouped.tree.not_nil!
    grouped_prefixes = adamas_try_prefix_nodes(grouped_tree)
    grouped_prefixes.size.should eq(1)
    grouped_prefix = grouped_prefixes.first
    adamas_try_prefix_assert_span(grouped_tree, grouped_prefix, "try(read_header(bytes))")
    grouped_operand = grouped_tree.resolve(grouped_prefix.children.first)
    grouped_operand.kind.expressions_paren?.should be_true
    grouped_operand.span.start_byte.should eq(grouped_source.byte_index("(read_header(bytes))").not_nil!.to_i64)
    grouped_operand.span.end_byte.should eq(grouped_operand.span.start_byte + "(read_header(bytes))".bytesize.to_i64)
    adamas_try_prefix_text(grouped_tree, grouped_operand).should eq("(read_header(bytes))")
    grouped_operand.children.size.should eq(1)
    grouped_call = grouped_tree.resolve(grouped_operand.children.first)
    grouped_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    grouped_call.name.should eq("read_header")
    grouped_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    grouped_call.children.size.should eq(1)
    grouped_argument = grouped_tree.resolve(grouped_call.children.first)
    grouped_argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    grouped_argument.name.should eq("bytes")
    adamas_try_prefix_binding(spaced_tree, spaced_call.ref).should eq(
      adamas_try_prefix_binding(grouped_tree, grouped_call.ref)
    )
  end

  it "binds addition and disjunction outside each prefix" do
    source = "try(left_read()) + try right_read() or fallback"
    result = adamas_try_prefix_complete!(source)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    root.children.size.should eq(2)

    addition = tree.resolve(root.children.first)
    addition.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    addition.name.should eq("+")
    addition.call_form.should eq(AdamasV2::CallForm::Operator)
    addition.children.size.should eq(2)

    left = tree.resolve(addition.children.first)
    adamas_try_prefix_assert_span(tree, left, "try(left_read())")
    left_group = tree.resolve(left.children.first)
    left_group.kind.expressions_paren?.should be_true
    left_call = tree.resolve(left_group.children.first)
    left_call.name.should eq("left_read")
    right = tree.resolve(addition.children.last)
    adamas_try_prefix_assert_span(tree, right, "try right_read()")
    right_call = tree.resolve(right.children.first)
    right_call.name.should eq("right_read")
    tree.resolve(root.children.last).name.should eq("fallback")
    adamas_try_prefix_nodes(tree).size.should eq(2)
  end

  it "keeps member calls and indexing inside the prefix and permits a grouped result receiver" do
    member_source = "try header.kind"
    member_tree = adamas_try_prefix_complete!(member_source).tree.not_nil!
    member_prefix = adamas_try_prefix_node(member_tree)
    adamas_try_prefix_assert_span(member_tree, member_prefix, member_source)
    member = member_tree.resolve(member_prefix.children.first)
    member.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    member.name.should eq("kind")
    member.call_form.should eq(AdamasV2::CallForm::Receiver)
    member_tree.resolve(member.children.first).name.should eq("header")

    call_source = "try read_header(bytes)"
    call_tree = adamas_try_prefix_complete!(call_source).tree.not_nil!
    call_prefix = adamas_try_prefix_node(call_tree)
    call_operand = call_tree.resolve(call_prefix.children.first)
    call_operand.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call_operand.name.should eq("read_header")
    call_operand.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)

    index_source = "try bytes[0]"
    index_tree = adamas_try_prefix_complete!(index_source).tree.not_nil!
    index_prefix = adamas_try_prefix_node(index_tree)
    adamas_try_prefix_assert_span(index_tree, index_prefix, index_source)
    index = index_tree.resolve(index_prefix.children.first)
    index.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    index.name.should eq("[]")
    index.call_form.should eq(AdamasV2::CallForm::IndexRead)
    index.children.size.should eq(2)
    index_tree.resolve(index.children.first).name.should eq("bytes")
    index_tree.resolve(index.children.last).value.should eq("0")

    selector_source = "(try decoded).kind"
    selector_tree = adamas_try_prefix_complete!(selector_source).tree.not_nil!
    selector = selector_tree.resolve(selector_tree.root)
    selector.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    selector.name.should eq("kind")
    selector.call_form.should eq(AdamasV2::CallForm::Receiver)
    receiver = selector_tree.resolve(selector.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    adamas_try_prefix_text(selector_tree, receiver).should eq("(try decoded)")
    receiver.children.size.should eq(1)
    grouped_prefix = selector_tree.resolve(receiver.children.first)
    adamas_try_prefix_assert_span(selector_tree, grouped_prefix, "try decoded")
    selector_tree.resolve(grouped_prefix.children.first).name.should eq("decoded")
  end

  it "keeps same-line multiline grouping and named arguments in the operand" do
    grouped_source = "try (\n  read_header(bytes)\n)"
    grouped_tree = adamas_try_prefix_complete!(grouped_source).tree.not_nil!
    grouped_prefix = adamas_try_prefix_node(grouped_tree)
    adamas_try_prefix_assert_span(grouped_tree, grouped_prefix, grouped_source)
    operand = grouped_tree.resolve(grouped_prefix.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    adamas_try_prefix_text(grouped_tree, operand).should eq("(\n  read_header(bytes)\n)")
    grouped_call = grouped_tree.resolve(operand.children.first)
    grouped_call.name.should eq("read_header")
    grouped_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)

    named_source = "try read_header(bytes, at: 2)"
    named_tree = adamas_try_prefix_complete!(named_source).tree.not_nil!
    named_prefix = adamas_try_prefix_node(named_tree)
    adamas_try_prefix_assert_span(named_tree, named_prefix, named_source)
    call = named_tree.resolve(named_prefix.children.first)
    call.name.should eq("read_header")
    call.children.size.should eq(2)
    named = named_tree.resolve(call.children.last)
    named.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    named.name.should eq("at")
    key_span = named.name_span.not_nil!
    adamas_try_prefix_text(named_tree, named).should eq("at: 2")
    adamas_try_prefix_text(named_tree, named_tree.resolve(named.children.first)).should eq("2")
    named_tree.revision.bytes[key_span.start_byte.to_i...key_span.end_byte.to_i].should eq("at".to_slice)
  end

  it "attaches do/end to the operand call or enclosing consume call as written" do
    source = "def direct(bytes)\n  try read_header(bytes) do |header|\n    observe_header(header)\n  end\nend\n"
    tree = adamas_try_prefix_complete!(source).tree.not_nil!
    prefixes = adamas_try_prefix_nodes(tree)
    prefixes.size.should eq(1)
    prefix = prefixes.first
    adamas_try_prefix_assert_span(tree, prefix, "try read_header(bytes) do |header|\n    observe_header(header)\n  end")
    operand = tree.resolve(prefix.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    operand.children.size.should eq(2)
    call = tree.resolve(operand.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("read_header")
    block = tree.resolve(operand.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["header"])
    body = adamas_try_prefix_single_expression(tree, block.children.first)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    body.name.should eq("observe_header")
    body.children.size.should eq(1)
    tree.resolve(body.children.first).name.should eq("header")

    outer_source = "def wrapped(bytes)\n  consume(try read_header(bytes)) do |result|\n    observe_consumed(result)\n  end\nend\n"
    outer_tree = adamas_try_prefix_complete!(outer_source).tree.not_nil!
    outer_calls = outer_tree.nodes.select(&.kind.call_with_block?)
    outer_calls.size.should eq(1)
    outer = outer_calls.first
    outer.children.size.should eq(2)
    consume = outer_tree.resolve(outer.children.first)
    consume.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    consume.name.should eq("consume")
    consume.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    consume.children.size.should eq(1)
    nested_prefix = outer_tree.resolve(consume.children.first)
    adamas_try_prefix_assert_span(outer_tree, nested_prefix, "try read_header(bytes)")
    outer_block = outer_tree.resolve(outer.children.last)
    outer_block.block_parameters.map(&.name).should eq(["result"])
    outer_body = adamas_try_prefix_single_expression(outer_tree, outer_block.children.first)
    outer_body.name.should eq("observe_consumed")
    outer_tree.resolve(outer_body.children.first).name.should eq("result")
  end

  it "keeps blocks inside the complete grouped propagation operand" do
    {"do\n  observe()\nend", "{ observe() }"}.each do |block|
      outside = "try(read()) #{block}"
      refused = adamas_try_prefix_parse(outside)
      refused.status.should eq(AdamasV2::ParseStatus::Unsupported), outside
      refused.tree.should be_nil

      inside = "try(read() #{block})"
      tree = adamas_try_prefix_complete!(inside).tree.not_nil!
      propagation = adamas_try_prefix_node(tree)
      adamas_try_prefix_assert_span(tree, propagation, inside)
      group = tree.resolve(propagation.children.first)
      group.kind.expressions_paren?.should be_true
      group.children.size.should eq(1)
      operand = tree.resolve(group.children.first)
      operand.kind.call_with_block?.should be_true
      operand.children.size.should eq(2)
      tree.resolve(operand.children.first).name.should eq("read")
      tree.resolve(operand.children.last).kind.block?.should be_true
    end
  end

  it "keeps named arguments with their calls around a propagation prefix" do
    source = "consume(try(read_header().payload(at: 2)), fallback: 0)"
    tree = adamas_try_prefix_complete!(source).tree.not_nil!
    outer = tree.resolve(tree.root)
    outer.name.should eq("consume")
    prefix = tree.resolve(outer.children.first)
    adamas_try_prefix_assert_span(tree, prefix, "try(read_header().payload(at: 2))")
    group = tree.resolve(prefix.children.first)
    group.kind.expressions_paren?.should be_true
    member = tree.resolve(group.children.first)
    member.name.should eq("payload")
    member.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    tree.resolve(member.children.first).name.should eq("read_header")
    tree.resolve(member.children.last).name.should eq("at")
    tree.resolve(outer.children.last).name.should eq("fallback")

    source = "consume(try read_header(), fallback: 0)"
    tree = adamas_try_prefix_complete!(source).tree.not_nil!
    outer = tree.resolve(tree.root)
    adamas_try_prefix_assert_span(tree, tree.resolve(outer.children.first), "try read_header()")
    tree.resolve(outer.children.last).name.should eq("fallback")
  end

  it "refuses suffixes after an immediately grouped operand" do
    [
      {"try(read_header()).value", "(read_header()).value"},
      {"try (read_header()).value", "(read_header()).value"},
      {"try(read_header())[0]", "(read_header())[0]"},
      {"try(read_header())\n  .value", "(read_header())\n  .value"},
      {"consume(try(read_header()).payload(at: 2), fallback: 0)", "(read_header()).payload(at: 2)"},
    ].each do |source, ambiguous_operand|
      result = adamas_try_prefix_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), source
      result.tree.should be_nil, source
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken), source
      issue.message.should contain("group the full try operand or the try result"), source
      range = issue.range.as(AdamasV2::SourceSpan)
      String.new(result.revision.bytes[range.start_byte.to_i...range.end_byte.to_i]).should eq(ambiguous_operand)
    end
  end

  it "gives indexing inside the operand and indexing the result different trees" do
    inner_tree = adamas_try_prefix_complete!("try(read_header()[0])").tree.not_nil!
    inner_prefix = adamas_try_prefix_node(inner_tree)
    inner_group = inner_tree.resolve(inner_prefix.children.first)
    inner_group.kind.expressions_paren?.should be_true
    inner_access = inner_tree.resolve(inner_group.children.first)
    inner_access.call_form.should eq(AdamasV2::CallForm::IndexRead)
    inner_tree.resolve(inner_access.children.first).name.should eq("read_header")

    outer_tree = adamas_try_prefix_complete!("(try read_header())[0]").tree.not_nil!
    outer_access = outer_tree.resolve(outer_tree.root)
    outer_access.call_form.should eq(AdamasV2::CallForm::IndexRead)
    outer_group = outer_tree.resolve(outer_access.children.first)
    outer_group.kind.expressions_paren?.should be_true
    outer_prefix = outer_tree.resolve(outer_group.children.first)
    adamas_try_prefix_assert_span(outer_tree, outer_prefix, "try read_header()")
  end

  it "keeps control expression frames inside the prefix and receiver calls before postfix if" do
    {
      "try if condition()\n  read_header()\nelse\n  fallback()\nend" => AdamasV2::SyntaxNodeKind::If,
      "try while condition()\n  read_header()\nend"                  => AdamasV2::SyntaxNodeKind::While,
    }.each do |source, kind|
      tree = adamas_try_prefix_complete!(source).tree.not_nil!
      prefix = adamas_try_prefix_node(tree)
      adamas_try_prefix_assert_span(tree, prefix, source)
      operand = tree.resolve(prefix.children.first)
      operand.kind.should eq(kind)
      tree.resolve(operand.children.first).name.should eq("condition")
    end

    tree = adamas_try_prefix_complete!("value.try if condition()").tree.not_nil!
    modifier = tree.resolve(tree.root)
    modifier.kind.if?.should be_true
    call = tree.resolve(modifier.children[1])
    call.name.should eq("try")
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    adamas_try_prefix_nodes(tree).should be_empty
  end

  it "keeps the prefix in the value slot of a typed property initializer" do
    source = "class Reader\n  property header : Int32 = try read_header()\nend\n"
    tree = adamas_try_prefix_complete!(source).tree.not_nil!
    declaration = tree.nodes.find(&.kind.type_declaration?).not_nil!
    declaration.children.size.should eq(3)
    prefix = tree.resolve(declaration.children.last)
    adamas_try_prefix_assert_span(tree, prefix, "try read_header()")
    tree.resolve(prefix.children.first).name.should eq("read_header")
  end

  it "rejects an operand that starts after LF or CRLF, including after a line comment" do
    [
      "try\nread_header(bytes)",
      "try\r\nread_header(bytes)",
      "try # operand follows\nread_header(bytes)",
      "try # operand follows\r\nread_header(bytes)",
      "try \\\nread_header(bytes)",
    ].each do |source|
      result = adamas_try_prefix_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), source
      result.tree.should be_nil, source
      result.root.should be_nil, source
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression), source
    end
  end

  it "keeps explicit receiver methods named try as ordinary calls" do
    source = "class TryReceiverProbe\n  def run(x : Int32, value : Int32)\n    x.try(value)\n    self.try(value)\n    x.try { |item| observe(item) }\n    consume(try: value)\n  end\nend\n"
    result = adamas_try_prefix_complete!(source)
    tree = result.tree.not_nil!
    calls = tree.nodes.select { |node| node.kind.call? && node.name == "try" }
    direct_calls = calls.select { |call| call.call_form == AdamasV2::CallForm::ReceiverParenthesized }
    direct_calls.size.should eq(2)
    direct_calls.each do |call|
      call.children.size.should eq(2)
      tree.resolve(call.children.last).name.should eq("value")
    end
    receiver_names = direct_calls.map { |call| tree.resolve(call.children.first).name }
    receiver_names.should eq(["x", "self"])

    receiver_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    receiver_try = tree.resolve(receiver_block.children.first)
    receiver_try.name.should eq("try")
    receiver_try.call_form.should eq(AdamasV2::CallForm::Receiver)
    tree.resolve(receiver_block.children.last).block_parameters.map(&.name).should eq(["item"])
    named_consume = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    named_consume.children.size.should eq(1)
    named_try = tree.resolve(named_consume.children.first)
    named_try.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    named_try.name.should eq("try")
    adamas_try_prefix_nodes(tree).should be_empty
  end

  it "keeps Crystal try(expr) and try expr as ordinary calls" do
    {
      {"try(value)", AdamasV2::CallForm::ParenthesizedDirect},
      {"try value", AdamasV2::CallForm::ImplicitArguments},
    }.each do |source, form|
      result = adamas_try_prefix_parse(source, AdamasV2::SourceLanguageProfile::Crystal)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      call = tree.resolve(tree.root)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      call.name.should eq("try")
      call.call_form.should eq(form)
      call.children.size.should eq(1)
      adamas_try_prefix_nodes(tree).should be_empty
    end

    result = adamas_try_prefix_parse("try(value).member", AdamasV2::SourceLanguageProfile::Crystal)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    member = tree.resolve(tree.root)
    member.name.should eq("member")
    receiver = tree.resolve(member.children.first)
    receiver.name.should eq("try")
    receiver.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    adamas_try_prefix_nodes(tree).should be_empty
  end
end

describe "Experimental Adamas propagation before member access" do
  {
    {"read()?.value", "(try read()).value"},
    {"a.read(1)?.value", "(try a.read(1)).value"},
    {"read()?.header()?.size", "(try((try read()).header())).size"},
    {"read()?.count = 1", "(try read()).count = 1"},
    {"read()?.items[0]", "(try read()).items[0]"},
    {"read()?.ok ? 1 : 0", "(try read()).ok ? 1 : 0"},
    {"read()?.nil?", "(try read()).nil?"},
    {"read()?.items[0] = 1", "(try read()).items[0] = 1"},
    {"read()?.value + 1", "(try read()).value + 1"},
    {"consume(read()?.value)", "consume((try read()).value)"},
  }.each do |short, long|
    it "gives #{short} the same binding as #{long}" do
      tree = adamas_try_prefix_complete!(short).tree.not_nil!
      explicit = adamas_try_prefix_complete!(long).tree.not_nil!
      adamas_try_prefix_binding(tree, tree.root).should eq(adamas_try_prefix_binding(explicit, explicit.root))
      markers = adamas_try_prefix_nodes(tree)
      markers.size.should eq(short.scan(/\?\./).size)
      markers.each do |marker|
        operand = tree.resolve(marker.children.first)
        marker.span.start_byte.should eq(operand.span.start_byte)
        marker.span.end_byte.should eq(operand.span.end_byte + 1)
        adamas_try_prefix_text(tree, marker).should end_with(")?")
      end
      adamas_try_prefix_parse(short, AdamasV2::SourceLanguageProfile::Crystal).tree.should be_nil
    end
  end

  {"read?.value", "a.read?.value", "items[1]?.value", "ready() ? 1 : 0"}.each do |source|
    it "preserves the existing reading of #{source}" do
      tree = adamas_try_prefix_complete!(source).tree.not_nil!
      adamas_try_prefix_nodes(tree).should be_empty
    end
  end

  {"read() ?.value", "read()? .value", "read()?\n.value", "read()?.", "(read())?.value", "(1)?.value"}.each do |source|
    it "refuses a misplaced marker in #{source.inspect}" do
      adamas_try_prefix_parse(source).tree.should be_nil
    end
  end
end
