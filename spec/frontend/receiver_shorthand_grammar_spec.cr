require "../spec_helper"

private def receiver_shorthand_grammar_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-shorthand-grammar", "mem://receiver-shorthand-grammar/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_shorthand_grammar_method_source(expression : String) : String
  "class ReceiverShorthandGrammarProbe\n  def run(values : Array(Int32), fallback : Int32)\n    #{expression}\n  end\nend\n"
end

private def receiver_shorthand_grammar_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def receiver_shorthand_grammar_assert_command_block!(
  tree : AdamasV2::SyntaxTree,
  source : String,
  block : AdamasV2::SyntaxNode,
  marker : String = "&.inspect(io)",
  captured_name : String = "io",
) : Nil
  block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
  receiver_shorthand_grammar_text(tree, block).should eq(marker)
  block.children.size.should eq(1)
  body = tree.resolve(block.children.first)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  body.name.should eq("inspect")
  body.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
  body.children.size.should eq(2)

  placeholder = tree.resolve(body.children.first)
  placeholder.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
  marker_start = source.index(marker).not_nil!.to_i64
  block.span.start_byte.should eq(marker_start)
  block.span.end_byte.should eq(marker_start + marker.bytesize.to_i64)
  placeholder.span.start_byte.should eq(marker_start + 1)
  placeholder.span.end_byte.should eq(marker_start + 1)

  captured = tree.resolve(body.children[1])
  captured.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  captured.name.should eq(captured_name)
  receiver_shorthand_grammar_text(tree, captured).should eq(captured_name)
  captured.span.start_byte.should be > marker_start
end

private def receiver_shorthand_grammar_complete(source : String, label : String) : AdamasV2::SyntaxTree
  result = receiver_shorthand_grammar_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should be_nil, label
  result.tree.not_nil!
end

private def receiver_shorthand_grammar_collect_owned_receivers(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::NodeRef,
  found : Array(AdamasV2::SyntaxNode),
) : Nil
  node = tree.resolve(root)
  return if node.kind.shorthand_block?

  found << node if node.kind.implicit_block_receiver?
  node.children.each do |child|
    receiver_shorthand_grammar_collect_owned_receivers(tree, child, found)
  end
end

private def receiver_shorthand_grammar_contains_ref?(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::NodeRef,
  target : AdamasV2::NodeRef,
) : Bool
  return true if root == target
  tree.resolve(root).children.any? do |child|
    receiver_shorthand_grammar_contains_ref?(tree, child, target)
  end
end

describe "receiver shorthand in ordinary expression grammar" do
  it "attaches the final shorthand block after positional arguments" do
    expression = "values.map(1, &.positive?)"
    source = receiver_shorthand_grammar_method_source(expression)
    tree = receiver_shorthand_grammar_complete(source, "receiver-prefix")
    calls = tree.nodes.select do |node|
      node.kind.call? && node.name == "map" && node.call_form == AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
    end
    calls.size.should eq(1)
    call = calls.first
    call.children.size.should eq(3)
    receiver = tree.resolve(call.children[0])
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("values")
    argument = tree.resolve(call.children[1])
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    receiver_shorthand_grammar_text(tree, argument).should eq("1")
    block = tree.resolve(call.children[2])
    block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    receiver_shorthand_grammar_text(tree, block).should eq("&.positive?")
    name_span = call.name_span.not_nil!
    String.new(tree.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq("map")
  end

  it "attaches shorthand to a parenthesized direct call" do
    source = receiver_shorthand_grammar_method_source("map(&.positive?)")
    tree = receiver_shorthand_grammar_complete(source, "direct-call")
    call = tree.nodes.find { |node| node.kind.call? && node.name == "map" }.not_nil!
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirectShorthand)
    call.children.size.should eq(1)
    block = tree.resolve(call.children.first)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    receiver_shorthand_grammar_text(tree, block).should eq("&.positive?")
  end

  it "attaches the final shorthand block to command calls after ordinary arguments" do
    source = "class ShorthandProbe\n  def self.run(io : IO)\n    join io, \", \", &.inspect(io)\n  end\nend\n"
    tree = receiver_shorthand_grammar_complete(source, "command-prefix")
    call_start = source.index("join io, \", \", &.inspect(io)").not_nil!.to_i64
    call = tree.nodes.find do |node|
      node.kind.call? && node.name == "join" && node.call_form == AdamasV2::CallForm::ImplicitArguments &&
        node.span.start_byte == call_start
    end.not_nil!
    call.children.size.should eq(3)
    expression = "join io, \", \", &.inspect(io)"
    receiver_shorthand_grammar_text(tree, call).should eq(expression)
    call.span.start_byte.should eq(call_start)
    call.span.end_byte.should eq(call_start + expression.bytesize.to_i64)

    name_span = call.name_span.not_nil!
    String.new(tree.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq("join")
    name_span.start_byte.should eq(call.span.start_byte)

    first = tree.resolve(call.children[0])
    first.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    first.name.should eq("io")
    receiver_shorthand_grammar_text(tree, first).should eq("io")
    second = tree.resolve(call.children[1])
    second.kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
    receiver_shorthand_grammar_text(tree, second).should eq("\", \"")
    block = tree.resolve(call.children.last)
    receiver_shorthand_grammar_assert_command_block!(tree, source, block)
  end

  it "keeps a grouped command prefix as one ordinary expression argument" do
    source = "class ShorthandProbe\n  def self.run(io : IO)\n    join (io), \", \", &.inspect(io)\n  end\nend\n"
    tree = receiver_shorthand_grammar_complete(source, "grouped-command-prefix")
    expression = "join (io), \", \", &.inspect(io)"
    start = source.index(expression).not_nil!.to_i64
    call = tree.nodes.find do |node|
      node.kind.call? && node.name == "join" && node.call_form == AdamasV2::CallForm::ImplicitArguments &&
        node.span.start_byte == start
    end.not_nil!
    call.children.size.should eq(3)
    receiver_shorthand_grammar_text(tree, call).should eq(expression)

    grouped = tree.resolve(call.children.first)
    grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    receiver_shorthand_grammar_text(tree, grouped).should eq("(io)")
    grouped.children.size.should eq(1)
    inner = tree.resolve(grouped.children.first)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    inner.name.should eq("io")
    receiver_shorthand_grammar_text(tree, inner).should eq("io")
    tree.resolve(call.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
    receiver_shorthand_grammar_assert_command_block!(tree, source, tree.resolve(call.children.last))
  end

  it "admits command shorthand with no prefix and with a receiver prefix" do
    no_prefix_source = "class ShorthandProbe\n  def self.run(io : IO)\n    emit &.inspect(io)\n  end\nend\n"
    no_prefix_tree = receiver_shorthand_grammar_complete(no_prefix_source, "command-no-prefix")
    no_prefix = no_prefix_tree.nodes.find do |node|
      node.kind.call? && node.name == "emit" && node.call_form == AdamasV2::CallForm::ImplicitArguments
    end.not_nil!
    no_prefix.children.size.should eq(1)
    receiver_shorthand_grammar_text(no_prefix_tree, no_prefix).should eq("emit &.inspect(io)")
    receiver_shorthand_grammar_assert_command_block!(
      no_prefix_tree,
      no_prefix_source,
      no_prefix_tree.resolve(no_prefix.children.first),
    )

    receiver_source = "class ShorthandProbe\n  def self.run(io : IO, receiver : ShorthandProbe)\n    receiver.join io, \", \", &.inspect(io)\n  end\nend\n"
    receiver_tree = receiver_shorthand_grammar_complete(receiver_source, "receiver-command-prefix")
    receiver_call = receiver_tree.nodes.find do |node|
      node.kind.call? && node.name == "join" && node.call_form == AdamasV2::CallForm::ReceiverCommandArguments
    end.not_nil!
    receiver_call.children.size.should eq(4)
    receiver_expression = "receiver.join io, \", \", &.inspect(io)"
    receiver_shorthand_grammar_text(receiver_tree, receiver_call).should eq(receiver_expression)
    receiver_start = receiver_source.index(receiver_expression).not_nil!.to_i64
    receiver_call.span.start_byte.should eq(receiver_start)
    receiver_call.span.end_byte.should eq(receiver_start + receiver_expression.bytesize.to_i64)
    receiver_name_span = receiver_call.name_span.not_nil!
    String.new(receiver_tree.revision.bytes[receiver_name_span.start_byte.to_i...receiver_name_span.end_byte.to_i]).should eq("join")
    receiver = receiver_tree.resolve(receiver_call.children[0])
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("receiver")
    receiver_shorthand_grammar_text(receiver_tree, receiver).should eq("receiver")
    receiver_tree.resolve(receiver_call.children[1]).name.should eq("io")
    receiver_tree.resolve(receiver_call.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::StringLiteral)
    receiver_shorthand_grammar_assert_command_block!(
      receiver_tree,
      receiver_source,
      receiver_tree.resolve(receiver_call.children.last),
    )
  end

  it "composes command shorthand through nested blocks, chained bodies, and comma newlines" do
    nested_source = "class ShorthandProbe\n  def self.run(io : IO, values : Array(String))\n    emit values, &.map(&.inspect(io))\n  end\nend\n"
    nested_tree = receiver_shorthand_grammar_complete(nested_source, "nested-command-shorthand")
    outer = nested_tree.nodes.find do |node|
      node.kind.call? && node.name == "emit" && node.call_form == AdamasV2::CallForm::ImplicitArguments
    end.not_nil!
    outer.children.size.should eq(2)
    nested_tree.resolve(outer.children.first).name.should eq("values")
    outer_block = nested_tree.resolve(outer.children.last)
    outer_block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    receiver_shorthand_grammar_text(nested_tree, outer_block).should eq("&.map(&.inspect(io))")
    map = nested_tree.resolve(outer_block.children.first)
    map.name.should eq("map")
    map.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
    map.children.size.should eq(2)
    map_receiver = nested_tree.resolve(map.children.first)
    map_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    inner_block = nested_tree.resolve(map.children.last)
    inner_block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    inner_block.span.start_byte.should be > outer_block.span.start_byte
    inner_body = nested_tree.resolve(inner_block.children.first)
    inner_body.name.should eq("inspect")
    inner_body.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    nested_tree.resolve(inner_body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    captured = nested_tree.resolve(inner_body.children[1])
    captured.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    captured.name.should eq("io")
    receiver_shorthand_grammar_text(nested_tree, captured).should eq("io")
    placeholders = nested_tree.nodes.select(&.kind.implicit_block_receiver?).sort_by(&.span.start_byte)
    placeholders.size.should eq(2)
    expected_placeholder_starts = [
      nested_source.index("&.map").not_nil!.to_i64 + 1,
      nested_source.index("&.inspect").not_nil!.to_i64 + 1,
    ].sort
    placeholders.map(&.span.start_byte).should eq(expected_placeholder_starts)
    placeholders.map(&.ref).uniq.size.should eq(2)

    chained_source = "class ShorthandProbe\n  def self.run(io : IO, values : Array(String))\n    emit values, &.inspect(io).upcase\n  end\nend\n"
    chained_tree = receiver_shorthand_grammar_complete(chained_source, "chained-command-shorthand")
    chained_block = chained_tree.nodes.find(&.kind.shorthand_block?).not_nil!
    chained_body = chained_tree.resolve(chained_block.children.first)
    chained_body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    chained_body.name.should eq("upcase")
    inspect_call = chained_tree.resolve(chained_body.children.first)
    inspect_call.name.should eq("inspect")
    inspect_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    chained_tree.resolve(inspect_call.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    chained_tree.resolve(inspect_call.children[1]).name.should eq("io")

    newline_source = "class ShorthandProbe\n  def self.run(io : IO)\n    join io,\n      \", \",\n      &.inspect(io)\n  end\nend\n"
    newline_tree = receiver_shorthand_grammar_complete(newline_source, "command-prefix-newline")
    newline_call = newline_tree.nodes.find do |node|
      node.kind.call? && node.name == "join" && node.call_form == AdamasV2::CallForm::ImplicitArguments
    end.not_nil!
    newline_call.children.size.should eq(3)
    receiver_shorthand_grammar_text(newline_tree, newline_call).should eq("join io,\n      \", \",\n      &.inspect(io)")
    receiver_shorthand_grammar_assert_command_block!(
      newline_tree,
      newline_source,
      newline_tree.resolve(newline_call.children.last),
    )
  end

  it "keeps nested receiver-command shorthand on distinct placeholder spines" do
    source = "class ShorthandProbe\n  def self.run(io : IO, values : Array(Int32))\n    emit values, &.map io, &.inspect(io)\n  end\nend\n"
    tree = receiver_shorthand_grammar_complete(source, "nested-receiver-command-shorthand")
    expression = "emit values, &.map io, &.inspect(io)"
    start = source.index(expression).not_nil!.to_i64
    emit = tree.nodes.find do |node|
      node.kind.call? && node.name == "emit" && node.call_form == AdamasV2::CallForm::ImplicitArguments &&
        node.span.start_byte == start
    end.not_nil!
    emit.children.size.should eq(2)
    receiver_shorthand_grammar_text(tree, emit).should eq(expression)
    tree.resolve(emit.children.first).name.should eq("values")

    outer_block = tree.resolve(emit.children.last)
    outer_block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    receiver_shorthand_grammar_text(tree, outer_block).should eq("&.map io, &.inspect(io)")
    outer_body = tree.resolve(outer_block.children.first)
    outer_body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    outer_body.name.should eq("map")
    outer_body.call_form.should eq(AdamasV2::CallForm::ReceiverCommandArguments)
    outer_body.children.size.should eq(3)

    outer_placeholder = tree.resolve(outer_body.children.first)
    outer_placeholder.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    receiver_shorthand_grammar_text(tree, tree.resolve(outer_body.children[1])).should eq("io")
    inner_block = tree.resolve(outer_body.children.last)
    inner_block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    receiver_shorthand_grammar_text(tree, inner_block).should eq("&.inspect(io)")
    inner_body = tree.resolve(inner_block.children.first)
    inner_body.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    inner_body.name.should eq("inspect")
    inner_body.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    inner_placeholder = tree.resolve(inner_body.children.first)
    inner_placeholder.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    tree.resolve(inner_body.children[1]).name.should eq("io")

    expected_positions = [
      source.index("&.map").not_nil!.to_i64 + 1,
      source.index("&.inspect").not_nil!.to_i64 + 1,
    ].sort
    placeholders = tree.nodes.select(&.kind.implicit_block_receiver?).sort_by(&.span.start_byte)
    placeholders.size.should eq(2)
    placeholders.map(&.span.start_byte).should eq(expected_positions)
    placeholders.map(&.span.end_byte).should eq(expected_positions)
    placeholders.map(&.ref).uniq.size.should eq(2)
    placeholders[0].ref.should_not eq(placeholders[1].ref)
  end

  it "attaches explicit blocks to calls inside command shorthand" do
    sources = [
      {"brace-inner-block", "class ShorthandProbe\n  def self.run(io : IO)\n    join io, \", \", &.inspect(io) { |value| value }\n  end\nend\n", "{ |value| value }"},
      {"do-inner-block", "class ShorthandProbe\n  def self.run(io : IO)\n    join io, \", \", &.inspect(io) do |value|\n      value\n    end\n  end\nend\n", "do |value|\n      value\n    end"},
    ]
    sources.each do |(label, source, block_text)|
      tree = receiver_shorthand_grammar_complete(source, label)
      join = tree.nodes.find do |node|
        node.kind.call? && node.name == "join" && node.call_form == AdamasV2::CallForm::ImplicitArguments
      end.not_nil!
      join.children.size.should eq(3)
      shorthand = tree.resolve(join.children.last)
      shorthand.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
      receiver_shorthand_grammar_text(tree, shorthand).should eq("&.inspect(io) #{block_text}")

      attached = tree.resolve(shorthand.children.first)
      attached.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
      attached.children.size.should eq(2)
      inspect_call = tree.resolve(attached.children.first)
      inspect_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      inspect_call.name.should eq("inspect")
      inspect_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
      inspect_call.children.size.should eq(2)

      placeholder = tree.resolve(inspect_call.children.first)
      placeholder.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
      marker_start = source.index("&.").not_nil!.to_i64
      placeholder.span.start_byte.should eq(marker_start + 1)
      placeholder.span.end_byte.should eq(marker_start + 1)
      argument = tree.resolve(inspect_call.children.last)
      argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      argument.name.should eq("io")

      block = tree.resolve(attached.children.last)
      block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
      block.block_parameters.map(&.name).should eq(["value"])
      block_body = tree.resolve(block.children.first)
      block_body.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      block_body.name.should eq("value")
      receiver_shorthand_grammar_text(tree, block).should eq(block_text)
    end
  end

  it "keeps a same-call explicit block after shorthand tree-free" do
    source = "class ShorthandProbe\n  def run(values : Array(String))\n    values.select(&.strip) do |value|\n      value\n    end\n  end\nend\n"
    result = receiver_shorthand_grammar_parse(source, "same-call-shorthand-and-do")
    [AdamasV2::ParseStatus::Rejected, AdamasV2::ParseStatus::Unsupported].includes?(result.status).should be_true
    result.tree.should be_nil
    result.root.should be_nil
    result.issue.should_not be_nil
  end

  it "composes a later do block over the completed shorthand receiver chain" do
    source = "class ScalarProbe\n  def run(nodes : Array(Node))\n    nodes.select(&.kind.require?).sort_by do |node|\n      node.index\n    end\n  end\nend\n"
    tree = receiver_shorthand_grammar_complete(source, "shorthand-then-outer-do")
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)
    tree.nodes.count(&.kind.call_with_block?).should eq(1)

    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    wrapper.children.size.should eq(2)
    wrapper.span.start_byte.should eq(source.index("nodes.select").not_nil!.to_i64)
    outer_call = tree.resolve(wrapper.children.first)
    outer_call.kind.call?.should be_true
    outer_call.name.should eq("sort_by")
    outer_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    select_call = tree.resolve(outer_call.children.first)
    select_call.kind.call?.should be_true
    select_call.name.should eq("select")
    select_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
    select_call.children.size.should eq(2)
    shorthand = tree.resolve(select_call.children.last)
    shorthand.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    receiver_shorthand_grammar_text(tree, shorthand).should eq("&.kind.require?")
    shorthand_body = tree.resolve(shorthand.children.first)
    shorthand_body.kind.call?.should be_true
    shorthand_body.name.should eq("require?")
    kind_call = tree.resolve(shorthand_body.children.first)
    kind_call.kind.call?.should be_true
    kind_call.name.should eq("kind")
    receiver = tree.resolve(kind_call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    marker = source.index("&.").not_nil!.to_i64
    receiver.span.start_byte.should eq(marker + 1)
    receiver.span.end_byte.should eq(marker + 1)

    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.end_span.should_not be_nil
    wrapper.span.end_byte.should eq(block.end_span.not_nil!.end_byte)
    block.block_parameters.map(&.name).should eq(["node"])
    body = tree.resolve(block.children.first)
    body.kind.call?.should be_true
    body.name.should eq("index")
    body.call_form.should eq(AdamasV2::CallForm::Receiver)
    node_receiver = tree.resolve(body.children.first)
    node_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    node_receiver.name.should eq("node")
    receiver_shorthand_grammar_text(tree, node_receiver).should eq("node")
    String.new(tree.revision.bytes[wrapper.span.start_byte.to_i...wrapper.span.end_byte.to_i]).should eq("nodes.select(&.kind.require?).sort_by do |node|\n      node.index\n    end")
  end

  it "captures source locals in command shorthand at file, nominal, and typed Proc owners" do
    fixtures = {
      {
        "file-root-local",
        "captured = 1\nemit captured, &.inspect(captured)\n",
        false,
      },
      {
        "nominal-body-local",
        "class ShorthandProbe\n  captured = 1\n  emit captured, &.inspect(captured)\nend\n",
        false,
      },
      {
        "typed-proc-outer-local",
        "class ShorthandProbe\n  def run\n    captured = 1\n    callback = ->(unused : Int32) { emit captured, &.inspect(captured) }\n    callback\n  end\nend\n",
        true,
      },
    }

    fixtures.each do |(label, source, proc_owner)|
      tree = receiver_shorthand_grammar_complete(source, "owner-#{label}")
      call = tree.nodes.find do |node|
        node.kind.call? && node.name == "emit" && node.call_form == AdamasV2::CallForm::ImplicitArguments
      end.not_nil!
      call.children.size.should eq(2), label
      argument = tree.resolve(call.children.first)
      argument.kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
      argument.name.should eq("captured"), label
      receiver_shorthand_grammar_text(tree, argument).should eq("captured"), label
      block = tree.resolve(call.children.last)
      receiver_shorthand_grammar_assert_command_block!(
        tree,
        source,
        block,
        "&.inspect(captured)",
        "captured",
      )

      if proc_owner
        proc_literal = tree.nodes.find { |node| node.kind.to_s == "ProcLiteral" }.not_nil!
        receiver_shorthand_grammar_contains_ref?(tree, proc_literal.ref, call.ref).should be_true, label
      elsif label == "nominal-body-local"
        class_definition = tree.nodes.find { |node| node.kind.to_s == "ClassDef" }.not_nil!
        receiver_shorthand_grammar_contains_ref?(tree, class_definition.ref, call.ref).should be_true, label
      else
        tree.nodes.any? { |node| %w[ClassDef MethodDef FunctionDef].includes?(node.kind.to_s) }.should be_false, label
      end
    end
  end

  it "composes in a condition and an ordinary assignment value" do
    conditional = receiver_shorthand_grammar_method_source("if values.any?(&.positive?)\n  1\nelse\n  0\nend")
    condition_tree = receiver_shorthand_grammar_complete(conditional, "condition")
    condition_tree.nodes.any? { |node| node.kind.call? && node.name == "any?" && node.children.any? { |child| condition_tree.resolve(child).kind.shorthand_block? } }.should be_true

    assigned = receiver_shorthand_grammar_method_source("result = values.map(&.to_s) || fallback")
    assignment_tree = receiver_shorthand_grammar_complete(assigned, "assignment-and-operator")
    assignment = assignment_tree.nodes.find(&.kind.assign?).not_nil!
    value = assignment_tree.resolve(assignment.children.last)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    value.children.size.should eq(2)
    left = assignment_tree.resolve(value.children[0])
    left.kind.call?.should be_true
    left.name.should eq("map")
    right = assignment_tree.resolve(value.children[1])
    right.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    right.name.should eq("fallback")
    assignment_tree.nodes.count(&.kind.shorthand_block?).should eq(1)
  end

  it "composes through an ordinary parent Call argument" do
    source = receiver_shorthand_grammar_method_source("accept(values.map(&.to_s))")
    tree = receiver_shorthand_grammar_complete(source, "nested-ordinary-call")
    accept = tree.nodes.find { |node| node.kind.call? && node.name == "accept" }.not_nil!
    accept.children.size.should eq(1)
    map = tree.resolve(accept.children.first)
    map.kind.call?.should be_true
    map.name.should eq("map")
    map.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)
  end

  it "composes under an existing explicit do-end callback" do
    source = receiver_shorthand_grammar_method_source("values.each do\n  accept(values.map(&.to_s))\nend")
    tree = receiver_shorthand_grammar_complete(source, "explicit-callback")
    tree.nodes.count(&.kind.call_with_block?).should eq(1)
    tree.nodes.count(&.kind.block?).should eq(1)
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)
    callback = tree.nodes.find(&.kind.call_with_block?).not_nil!
    block = tree.resolve(callback.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    tree.resolve(block.children.first).kind.call?.should be_true
  end

  it "admits exact equality member calls in ordinary and shorthand receiver chains" do
    explicit_source = "class ReceiverEqualityProbe\n  def run(value : Int32, other : Int32)\n    value.==(other)\n  end\nend\n"
    explicit_tree = receiver_shorthand_grammar_complete(explicit_source, "explicit-equality-member")
    explicit = explicit_tree.nodes.find { |node| node.kind.call? && node.name == "==" }.not_nil!
    explicit.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    explicit.children.size.should eq(2)
    explicit_tree.resolve(explicit.children[0]).name.should eq("value")
    explicit_tree.resolve(explicit.children[1]).name.should eq("other")
    explicit_name_span = explicit.name_span.not_nil!
    String.new(explicit_tree.revision.bytes[explicit_name_span.start_byte.to_i...explicit_name_span.end_byte.to_i]).should eq("==")

    shorthand_source = receiver_shorthand_grammar_method_source("values.find(&.name.==(fallback))")
    shorthand_tree = receiver_shorthand_grammar_complete(shorthand_source, "shorthand-equality-member")
    equality = shorthand_tree.nodes.find { |node| node.kind.call? && node.name == "==" }.not_nil!
    equality.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    equality.children.size.should eq(2)
    name_call = shorthand_tree.resolve(equality.children[0])
    name_call.kind.call?.should be_true
    name_call.name.should eq("name")
    name_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    shorthand_tree.resolve(name_call.children.first).kind.implicit_block_receiver?.should be_true
    shorthand_tree.resolve(equality.children[1]).name.should eq("fallback")
    equality_name_span = equality.name_span.not_nil!
    String.new(shorthand_tree.revision.bytes[equality_name_span.start_byte.to_i...equality_name_span.end_byte.to_i]).should eq("==")

    infix_source = receiver_shorthand_grammar_method_source("values == fallback")
    infix_tree = receiver_shorthand_grammar_complete(infix_source, "infix-equality")
    infix = infix_tree.nodes.find { |node| node.kind.call? && node.name == "==" }.not_nil!
    infix.call_form.should eq(AdamasV2::CallForm::Operator)
  end

  it "binds nested shorthand bodies to distinct source placeholders" do
    expression = "values.map(&.map(&.upcase))"
    source = receiver_shorthand_grammar_method_source(expression)
    tree = receiver_shorthand_grammar_complete(source, "nested-shorthand-body")
    blocks = tree.nodes.select(&.kind.shorthand_block?).sort_by(&.span.start_byte)
    blocks.size.should eq(2)
    markers = [] of Int64
    cursor = 0
    while marker = source.index("&.", cursor)
      markers << marker.to_i64
      cursor = marker + 2
    end
    markers.size.should eq(2)
    blocks.each_with_index do |block, index|
      block.span.start_byte.should eq(markers[index])
      owned = [] of AdamasV2::SyntaxNode
      receiver_shorthand_grammar_collect_owned_receivers(tree, block.children.first, owned)
      owned.select { |node| node.span.start_byte == markers[index] + 1 && node.span.end_byte == markers[index] + 1 }.size.should eq(1)
    end
    receiver_starts = tree.nodes.select(&.kind.implicit_block_receiver?).map(&.span.start_byte).sort
    expected_receiver_starts = markers.map { |marker| marker + 1 }.sort
    receiver_starts.should eq(expected_receiver_starts)
  end

  it "keeps named argument metadata ahead of the final shorthand block, including nesting" do
    expression = "values.map(key: helper(1), &.inner.map(tag: helper(2), &.upcase))"
    source = receiver_shorthand_grammar_method_source(expression)
    tree = receiver_shorthand_grammar_complete(source, "nested-named-prefix")
    calls = tree.nodes.select do |node|
      node.kind.call? && node.name == "map" && node.call_form == AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
    end.sort_by(&.span.start_byte)
    calls.size.should eq(2)
    outer = calls.first
    inner = calls.last
    named = tree.nodes.select { |node| node.kind.to_s == "NamedArgument" }.sort_by(&.span.start_byte)
    named.map(&.name).should eq(["key", "tag"])
    named.each do |argument|
      argument.children.size.should eq(1)
      span = argument.name_span.not_nil!
      String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(argument.name)
    end
    calls.each do |call|
      call.children.size.should eq(3)
      tree.resolve(call.children[1]).kind.to_s.should eq("NamedArgument")
      tree.resolve(call.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    end

    outer_receiver = tree.resolve(outer.children[0])
    outer_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    outer_receiver.name.should eq("values")
    outer_named = tree.resolve(outer.children[1])
    outer_named.name.should eq("key")
    outer_value = tree.resolve(outer_named.children.first)
    outer_value.kind.call?.should be_true
    outer_value.name.should eq("helper")
    outer_value.children.size.should eq(1)
    receiver_shorthand_grammar_text(tree, outer_value).should eq("helper(1)")
    outer_block = tree.resolve(outer.children.last)
    tree.resolve(outer_block.children.first).ref.should eq(inner.ref)

    inner_receiver = tree.resolve(inner.children.first)
    inner_receiver.kind.call?.should be_true
    inner_receiver.name.should eq("inner")
    inner_named = tree.resolve(inner.children[1])
    inner_named.name.should eq("tag")
    inner_value = tree.resolve(inner_named.children.first)
    inner_value.kind.call?.should be_true
    inner_value.name.should eq("helper")
    inner_value.children.size.should eq(1)
    receiver_shorthand_grammar_text(tree, inner_value).should eq("helper(2)")
    inner_block = tree.resolve(inner.children.last)
    receiver_shorthand_grammar_text(tree, inner_block).should eq("&.upcase")
  end

  it "does not publish malformed final shorthand layouts" do
    malformed = [
      {"empty-receiver-shorthand", "values.select(&.)"},
      {"multiple-receiver-shorthands", "values.select(&.strip, &.size)"},
      {"space-between-amp-and-dot", "values.map(1, & .upcase)"},
      {"newline-without-comma", "values.map(1\n      &.upcase)"},
      {"argument-after-block", "values.map(1, &.upcase, 2)"},
      {"trailing-comma-after-block", "values.map(1, &.upcase,)"},
      {"command-argument-after-block", %(join values, ", ", &.inspect(values), "later")},
      {"command-trailing-comma-after-block", "join values, \", \", &.inspect(values),"},
      {"command-trailing-prefix-comma", "join values, \", \","},
      {"command-space-between-amp-and-dot", "join values, \", \", & .inspect(values)"},
    ]
    malformed.each do |(label, expression)|
      result = receiver_shorthand_grammar_parse(receiver_shorthand_grammar_method_source(expression), label)
      [AdamasV2::ParseStatus::Rejected, AdamasV2::ParseStatus::Unsupported].includes?(result.status).should be_true, label
      result.tree.should be_nil, label
      result.root.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end
end
