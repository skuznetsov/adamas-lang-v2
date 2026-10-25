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
      {"space-between-amp-and-dot", "values.map(1, & .upcase)"},
      {"newline-without-comma", "values.map(1\n      &.upcase)"},
      {"argument-after-block", "values.map(1, &.upcase, 2)"},
      {"trailing-comma-after-block", "values.map(1, &.upcase,)"},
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
