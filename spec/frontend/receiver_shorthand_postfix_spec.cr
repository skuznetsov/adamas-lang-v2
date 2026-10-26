require "../spec_helper"

private def receiver_shorthand_postfix_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-shorthand-postfix", "mem://receiver-shorthand-postfix/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_shorthand_postfix_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def receiver_shorthand_postfix_descends_from?(
  tree : AdamasV2::SyntaxTree,
  root : AdamasV2::NodeRef,
  target : AdamasV2::NodeRef,
) : Bool
  return true if root == target

  tree.resolve(root).children.any? do |child|
    receiver_shorthand_postfix_descends_from?(tree, child, target)
  end
end

private def receiver_shorthand_postfix_tree(source : String, label : String) : AdamasV2::SyntaxTree
  result = receiver_shorthand_postfix_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should be_nil, label
  result.tree.not_nil!
end

private def receiver_shorthand_postfix_assert_call!(
  tree : AdamasV2::SyntaxTree,
  source : String,
  method_name : String,
  expected_form : AdamasV2::CallForm,
  expected_prefix_kinds : Array(String),
  expected_prefix_texts : Array(String),
  has_receiver : Bool,
) : AdamasV2::SyntaxNode
  expected_prefix_kinds.size.should eq(expected_prefix_texts.size)
  matches = tree.nodes.select do |node|
    node.kind.call? && node.name == method_name && node.call_form == expected_form
  end
  matches.size.should eq(1), "expected one #{expected_form} call named #{method_name}"
  call = matches.first
  receiver_offset = has_receiver ? 1 : 0
  call.children.size.should eq(receiver_offset + expected_prefix_kinds.size + 1)

  if has_receiver
    receiver = tree.resolve(call.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    receiver.name.should eq("values")
  end

  prefix_refs = call.children[receiver_offset...call.children.size - 1]
  prefix_nodes = prefix_refs.map { |ref| tree.resolve(ref) }
  prefix_nodes.map(&.kind.to_s).should eq(expected_prefix_kinds)
  prefix_nodes.map { |node| receiver_shorthand_postfix_text(tree, node.span) }.should eq(expected_prefix_texts)

  block = tree.resolve(call.children.last)
  block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
  block.name.should be_nil
  block.value.should be_nil
  block.name_span.should be_nil
  block.call_form.should be_nil
  block.children.size.should eq(1)
  marker_start = source.index("&.").not_nil!.to_i64
  block.span.start_byte.should eq(marker_start)

  body_ref = block.children.first
  body = tree.resolve(body_ref)
  body.span.start_byte.should eq(marker_start + 1)
  body.span.end_byte.should eq(block.span.end_byte)
  receiver_placeholders = tree.nodes.select do |node|
    node.kind.implicit_block_receiver? &&
      receiver_shorthand_postfix_descends_from?(tree, body_ref, node.ref)
  end
  receiver_placeholders.size.should eq(1)
  placeholder = receiver_placeholders.first
  placeholder.name.should be_nil
  placeholder.value.should be_nil
  placeholder.name_span.should be_nil
  placeholder.call_form.should be_nil
  placeholder.children.should be_empty
  placeholder.span.start_byte.should eq(marker_start + 1)
  placeholder.span.end_byte.should eq(marker_start + 1)

  body_suffix = tree.nodes.select do |node|
    node.kind.call? && node.name == "name" && node.call_form == AdamasV2::CallForm::Receiver
  end
  body_suffix.size.should eq(1)
  body_suffix.first.children.first.should eq(placeholder.ref)

  call.name.should eq(method_name)
  name_span = call.name_span.not_nil!
  receiver_shorthand_postfix_text(tree, name_span).should eq(method_name)
  expected_start = if has_receiver
                     tree.resolve(call.children.first).span.start_byte
                   else
                     name_span.start_byte
                   end
  call.span.start_byte.should eq(expected_start)
  call.span.end_byte.should be > block.span.end_byte
  receiver_shorthand_postfix_text(tree, call.span).should end_with(")")
  receiver_shorthand_postfix_text(tree, block.span).should start_with("&.")

  tree.nodes.any? do |node|
    node.kind.var? && node.name.try(&.matches?(/^__arg[0-9]+$/)) == true
  end.should be_false, "the source contains no authored synthetic shorthand argument"
  call
end

private def receiver_shorthand_postfix_assert_index_call!(
  tree : AdamasV2::SyntaxTree,
  source : String,
  statement : String,
  call_spelling : String,
  expected_form : AdamasV2::CallForm,
  prefix_texts : Array(String),
  index_argument_levels : Array(Array(String)),
  expected_index_name : String,
  expected_receiver_method : String,
) : AdamasV2::SyntaxNode
  matches = tree.nodes.select do |node|
    node.kind.call? && node.name == "map" && node.call_form == expected_form &&
      receiver_shorthand_postfix_text(tree, node.span) == call_spelling
  end
  matches.size.should eq(1), statement
  call = matches.first
  call.span.start_byte.should eq(source.index(call_spelling).not_nil!.to_i64)
  call.children.size.should eq(prefix_texts.size + 2)
  receiver = tree.resolve(call.children.first)
  receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  receiver.name.should eq("values")
  prefix_refs = call.children[1...call.children.size - 1]
  prefix_refs.map { |ref| receiver_shorthand_postfix_text(tree, tree.resolve(ref).span) }.should eq(prefix_texts)

  block = tree.resolve(call.children.last)
  block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
  block.children.size.should eq(1)
  marker_start = source.index("&.").not_nil!.to_i64
  block.span.start_byte.should eq(marker_start)
  block.span.end_byte.should eq(tree.resolve(block.children.first).span.end_byte)
  body_ref = block.children.first
  body = tree.resolve(body_ref)
  body.span.start_byte.should eq(marker_start + 1)

  current_ref = body_ref
  index_argument_levels.each do |expected_arguments|
    index_call = tree.resolve(current_ref)
    index_call.kind.call?.should be_true
    expected_form = if expected_index_name.ends_with?("?")
                      AdamasV2::CallForm::IndexReadSafe
                    else
                      AdamasV2::CallForm::IndexRead
                    end
    index_call.call_form.should eq(expected_form)
    index_call.name.should eq(expected_index_name)
    index_call.children.size.should eq(expected_arguments.size + 1)
    actual_arguments = index_call.children[1..].map do |ref|
      receiver_shorthand_postfix_text(tree, tree.resolve(ref).span)
    end
    actual_arguments.should eq(expected_arguments)
    current_ref = index_call.children.first
  end

  final_receiver = tree.resolve(current_ref)
  if expected_receiver_method.empty?
    final_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
  else
    final_receiver.kind.call?.should be_true
    final_receiver.call_form.should eq(AdamasV2::CallForm::Receiver)
    final_receiver.name.should eq(expected_receiver_method)
    final_receiver.children.size.should eq(1)
    final_receiver = tree.resolve(final_receiver.children.first)
    final_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
  end
  final_receiver.children.should be_empty
  final_receiver.span.start_byte.should eq(marker_start + 1)
  final_receiver.span.end_byte.should eq(marker_start + 1)
  call
end

private def receiver_shorthand_postfix_method_source(expression : String) : String
  [
    "class ReceiverShorthandPostfixProbe\n",
    "  def run(values : Array(Int32), fallback : Int32) : Int32\n",
    "    #{expression}\n",
    "  end\n",
    "end\n",
  ].join
end

private def receiver_shorthand_postfix_assert_not_published!(source : String, label : String) : Nil
  result = receiver_shorthand_postfix_parse(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
  result.tree.should be_nil, label
  result.root.should be_nil, label
  result.issue.should_not be_nil, label
end

describe "receiver shorthand as a postfix call argument" do
  it "publishes direct shorthand calls with zero, one, and multiple positional prefixes" do
    {
      {"direct-zero-prefix", "map(&.name)", [] of String, [] of String},
      {"direct-one-prefix", "map(1, &.name)", ["NumberLiteral"], ["1"]},
      {"direct-two-prefixes", "map(1, 2, &.name)", ["NumberLiteral", "NumberLiteral"], ["1", "2"]},
    }.each do |(label, expression, kinds, texts)|
      source = receiver_shorthand_postfix_method_source(expression)
      tree = receiver_shorthand_postfix_tree(source, label)
      receiver_shorthand_postfix_assert_call!(
        tree,
        source,
        "map",
        AdamasV2::CallForm::ParenthesizedDirectShorthand,
        kinds,
        texts,
        false
      )
    end
  end

  it "preserves the legacy receiver-only form and publishes receiver calls with prefixes" do
    legacy_source = receiver_shorthand_postfix_method_source("values.map(&.name)")
    legacy_tree = receiver_shorthand_postfix_tree(legacy_source, "receiver-legacy-zero-prefix")
    legacy_calls = legacy_tree.nodes.select do |node|
      node.kind.call? && node.name == "map" && node.call_form == AdamasV2::CallForm::ReceiverParenthesizedShorthand
    end
    legacy_calls.size.should eq(1)
    legacy_calls.first.children.size.should eq(2)
    legacy_tree.resolve(legacy_calls.first.children.first).name.should eq("values")

    {
      {"receiver-one-prefix", "values.map(1, &.name)", ["NumberLiteral"], ["1"]},
      {"receiver-two-prefixes", "values.map(1, 2, &.name)", ["NumberLiteral", "NumberLiteral"], ["1", "2"]},
    }.each do |(label, expression, kinds, texts)|
      source = receiver_shorthand_postfix_method_source(expression)
      tree = receiver_shorthand_postfix_tree(source, label)
      receiver_shorthand_postfix_assert_call!(
        tree,
        source,
        "map",
        AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments,
        kinds,
        texts,
        true
      )
    end
  end

  it "admits a line break after the prefix comma" do
    expression = "values.map(1,\n      &.name)"
    source = receiver_shorthand_postfix_method_source(expression)
    tree = receiver_shorthand_postfix_tree(source, "prefix-comma-newline")
    receiver_shorthand_postfix_assert_call!(
      tree,
      source,
      "map",
      AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments,
      ["NumberLiteral"],
      ["1"],
      true
    )
  end

  it "admits a comment and line break after the prefix comma" do
    expression = "values.map(1, # positional prefix\n      &.name)"
    source = receiver_shorthand_postfix_method_source(expression)
    tree = receiver_shorthand_postfix_tree(source, "prefix-comma-comment-newline")
    receiver_shorthand_postfix_assert_call!(
      tree,
      source,
      "map",
      AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments,
      ["NumberLiteral"],
      ["1"],
      true
    )
  end

  it "composes with common positional expression forms" do
    {
      {"array-prefix", "map([1, 2], &.name)", "NonemptyArrayLiteral", "[1, 2]", false},
      {"tuple-prefix", "values.map({1, 2}, &.name)", "TupleLiteral", "{1, 2}", true},
      {"call-prefix", "map(render(1), &.name)", "Call", "render(1)", false},
      {"grouped-prefix", "map((1 + 2), &.name)", "ExpressionsParen", "(1 + 2)", false},
      {"index-read-prefix", "values.map(values[0], &.name)", "Call", "values[0]", true},
    }.each do |(label, expression, prefix_kind, prefix_text, has_receiver)|
      source = receiver_shorthand_postfix_method_source(expression)
      tree = receiver_shorthand_postfix_tree(source, label)
      expected_form = if has_receiver
                        AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments
                      else
                        AdamasV2::CallForm::ParenthesizedDirectShorthand
                      end
      receiver_shorthand_postfix_assert_call!(
        tree,
        source,
        "map",
        expected_form,
        [prefix_kind],
        [prefix_text],
        has_receiver
      )

      if label == "index-read-prefix"
        map_call = tree.nodes.find do |node|
          node.kind.call? && node.name == "map" && node.call_form == expected_form
        end.not_nil!
        prefix = tree.resolve(map_call.children[1])
        prefix.kind.call?.should be_true
        prefix.call_form.should eq(AdamasV2::CallForm::IndexRead)
        prefix.name.should eq("[]")
        receiver_shorthand_postfix_text(tree, prefix.span).should eq("values[0]")
        prefix.children.size.should eq(2)
        tree.resolve(prefix.children[0]).name.should eq("values")

        index = tree.resolve(prefix.children[1])
        index.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
        receiver_shorthand_postfix_text(tree, index.span).should eq("0")
      end
    end
  end

  it "continues receiver chaining, grouping, and assignment around a prefixed shorthand" do
    chained_source = receiver_shorthand_postfix_method_source("values.map(1, &.name).first")
    chained_tree = receiver_shorthand_postfix_tree(chained_source, "receiver-chain-after-shorthand")
    map_call = receiver_shorthand_postfix_assert_call!(
      chained_tree,
      chained_source,
      "map",
      AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments,
      ["NumberLiteral"],
      ["1"],
      true
    )
    first_calls = chained_tree.nodes.select do |node|
      node.kind.call? && node.name == "first" && node.call_form == AdamasV2::CallForm::Receiver
    end
    first_calls.size.should eq(1)
    first_calls.first.children.first.should eq(map_call.ref)

    grouped_source = receiver_shorthand_postfix_method_source("(values.map(1, &.name))")
    grouped_tree = receiver_shorthand_postfix_tree(grouped_source, "grouped-shorthand-call")
    grouped = grouped_tree.nodes.select(&.kind.expressions_paren?)
    grouped.size.should eq(1)
    grouped.first.children.size.should eq(1)
    grouped_call = grouped_tree.resolve(grouped.first.children.first)
    grouped_call.kind.call?.should be_true
    grouped_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments)

    assignment_source = receiver_shorthand_postfix_method_source("result = values.map(1, &.name)")
    assignment_tree = receiver_shorthand_postfix_tree(assignment_source, "assigned-shorthand-call")
    assignments = assignment_tree.nodes.select(&.kind.assign?)
    assignments.size.should eq(1)
    assignments.first.children.size.should eq(2)
    assigned_call = assignment_tree.resolve(assignments.first.children.last)
    assigned_call.kind.call?.should be_true
    assigned_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments)
  end

  it "publishes shorthand receiver index reads with source-owned argument roles" do
    cases = {
      {"index-read", "values.map(&.[0])", "values.map(&.[0])", AdamasV2::CallForm::ReceiverParenthesizedShorthand, [] of String, [["0"]], "[]", ""},
      {"safe-index-read", "values.map(&.[0]?)", "values.map(&.[0]?)", AdamasV2::CallForm::ReceiverParenthesizedShorthand, [] of String, [["0"]], "[]?", ""},
      {"multiple-index-arguments", "values.map(&.[0, 1])", "values.map(&.[0, 1])", AdamasV2::CallForm::ReceiverParenthesizedShorthand, [] of String, [["0", "1"]], "[]", ""},
      {"spaced-dot-index-read", "values.map(&. [0])", "values.map(&. [0])", AdamasV2::CallForm::ReceiverParenthesizedShorthand, [] of String, [["0"]], "[]", ""},
      {"empty-index-read", "values.map(&.[])", "values.map(&.[])", AdamasV2::CallForm::ReceiverParenthesizedShorthand, [] of String, [[] of String], "[]", ""},
      {"spaced-empty-index-read", "values.map(&.[ ])", "values.map(&.[ ])", AdamasV2::CallForm::ReceiverParenthesizedShorthand, [] of String, [[] of String], "[]", ""},
      {"empty-safe-index-read", "values.map(&.[]?)", "values.map(&.[]?)", AdamasV2::CallForm::ReceiverParenthesizedShorthand, [] of String, [[] of String], "[]?", ""},
      {"spaced-empty-safe-index-read", "values.map(&.[ ]?)", "values.map(&.[ ]?)", AdamasV2::CallForm::ReceiverParenthesizedShorthand, [] of String, [[] of String], "[]?", ""},
      {"prefixed-index-chain", "values.map(1, &.[0][1])", "values.map(1, &.[0][1])", AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments, ["1"], [["1"], ["0"]], "[]", ""},
      {"method-then-index", "values.map(&.items[0])", "values.map(&.items[0])", AdamasV2::CallForm::ReceiverParenthesizedShorthand, [] of String, [["0"]], "[]", "items"},
      {"assignment-rhs", "result = values.map(&.[0])", "values.map(&.[0])", AdamasV2::CallForm::ReceiverParenthesizedShorthand, [] of String, [["0"]], "[]", ""},
      {"call-argument", "consume(values.map(&.[0]))", "values.map(&.[0])", AdamasV2::CallForm::ReceiverParenthesizedShorthand, [] of String, [["0"]], "[]", ""},
    }

    cases.each do |(label, statement, call_spelling, form, prefixes, argument_levels, index_name, receiver_method)|
      source = receiver_shorthand_postfix_method_source(statement)
      tree = receiver_shorthand_postfix_tree(source, "#{label}-shorthand-index")
      call = receiver_shorthand_postfix_assert_index_call!(
        tree,
        source,
        statement,
        call_spelling,
        form,
        prefixes,
        argument_levels,
        index_name,
        receiver_method,
      )
      if label == "assignment-rhs"
        assignment = tree.nodes.find(&.kind.assign?).not_nil!
        assignment.children.last.should eq(call.ref)
      elsif label == "call-argument"
        outer_call = tree.nodes.find do |node|
          node.kind.call? && node.name == "consume"
        end.not_nil!
        outer_call.children.should contain(call.ref)
      end
    end
  end

  it "keeps nested index shorthand placeholders attached to their nearest markers" do
    expression = "values.map(&.map(&.[0]))"
    source = receiver_shorthand_postfix_method_source(expression)
    tree = receiver_shorthand_postfix_tree(source, "nested-index-shorthand")
    outer_call = tree.nodes.find do |node|
      node.kind.call? && node.name == "map" &&
        node.call_form == AdamasV2::CallForm::ReceiverParenthesizedShorthand &&
        receiver_shorthand_postfix_text(tree, node.span) == expression
    end.not_nil!
    outer_block = tree.resolve(outer_call.children.last)
    outer_marker = source.index("&.").not_nil!.to_i64
    inner_marker = source.index("&.", outer_marker.to_i32 + 2).not_nil!.to_i64
    outer_block.span.start_byte.should eq(outer_marker)
    outer_body = tree.resolve(outer_block.children.first)
    outer_body.name.should eq("map")
    outer_body.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesizedShorthand)
    outer_placeholder = tree.resolve(outer_body.children.first)
    outer_placeholder.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    outer_placeholder.span.start_byte.should eq(outer_marker + 1)

    inner_block = tree.resolve(outer_body.children.last)
    inner_block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    inner_block.span.start_byte.should eq(inner_marker)
    inner_index = tree.resolve(inner_block.children.first)
    inner_index.call_form.should eq(AdamasV2::CallForm::IndexRead)
    inner_index.name.should eq("[]")
    inner_index.children.size.should eq(2)
    inner_placeholder = tree.resolve(inner_index.children.first)
    inner_placeholder.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    inner_placeholder.span.start_byte.should eq(inner_marker + 1)
    inner_placeholder.span.should_not eq(outer_placeholder.span)
    receiver_shorthand_postfix_text(tree, tree.resolve(inner_index.children.last).span).should eq("0")
  end

  it "preserves a method receiver after a shorthand index read" do
    expression = "values.map(&.[0].to_s)"
    source = receiver_shorthand_postfix_method_source(expression)
    tree = receiver_shorthand_postfix_tree(source, "index-then-method-shorthand")
    call = tree.nodes.find do |node|
      node.kind.call? && node.name == "map" && node.call_form == AdamasV2::CallForm::ReceiverParenthesizedShorthand &&
        receiver_shorthand_postfix_text(tree, node.span) == expression
    end.not_nil!
    marker = source.index("&.").not_nil!.to_i64
    block = tree.resolve(call.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::ShorthandBlock)
    block.span.start_byte.should eq(marker)
    body = tree.resolve(block.children.first)
    body.call_form.should eq(AdamasV2::CallForm::Receiver)
    body.name.should eq("to_s")
    body.children.size.should eq(1)
    index = tree.resolve(body.children.first)
    index.call_form.should eq(AdamasV2::CallForm::IndexRead)
    index.name.should eq("[]")
    index.children.size.should eq(2)
    placeholder = tree.resolve(index.children.first)
    placeholder.kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
    placeholder.span.start_byte.should eq(marker + 1)
    placeholder.span.end_byte.should eq(marker + 1)
    receiver_shorthand_postfix_text(tree, tree.resolve(index.children.last).span).should eq("0")
  end

  it "publishes a named positional prefix before the final shorthand block" do
    named = receiver_shorthand_postfix_method_source("values.map(label: 1, &.name)")
    tree = receiver_shorthand_postfix_tree(named, "named-prefix")
    call = receiver_shorthand_postfix_assert_call!(
      tree,
      named,
      "map",
      AdamasV2::CallForm::ReceiverParenthesizedShorthandWithArguments,
      ["NamedArgument"],
      ["label: 1"],
      true
    )
    argument = tree.resolve(call.children[1])
    argument.name.should eq("label")
    argument_name_span = argument.name_span.not_nil!
    receiver_shorthand_postfix_text(tree, argument_name_span).should eq("label")
    argument.children.size.should eq(1)
    value = tree.resolve(argument.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    receiver_shorthand_postfix_text(tree, value.span).should eq("1")
  end

  it "keeps nested prefix and final shorthand blocks in their own call slots" do
    nested = receiver_shorthand_postfix_method_source("map(values.map(&.inner), &.name)")
    tree = receiver_shorthand_postfix_tree(nested, "nested-shorthand-prefix")
    calls = tree.nodes.select { |node| node.kind.call? && node.name == "map" }
    calls.size.should eq(2)
    outer = calls.find { |node| node.call_form == AdamasV2::CallForm::ParenthesizedDirectShorthand }.not_nil!
    inner = calls.find { |node| node.call_form == AdamasV2::CallForm::ReceiverParenthesizedShorthand }.not_nil!
    outer.children.size.should eq(2)
    inner.children.size.should eq(2)
    tree.resolve(outer.children.first).ref.should eq(inner.ref)

    blocks = tree.nodes.select(&.kind.shorthand_block?).sort_by(&.span.start_byte)
    blocks.size.should eq(2)
    markers = [] of Int64
    cursor = 0
    while marker = nested.index("&.", cursor)
      markers << marker.to_i64
      cursor = marker + 2
    end
    markers.size.should eq(2)
    inner_block = tree.resolve(inner.children.last)
    outer_block = tree.resolve(outer.children.last)
    inner_block.ref.should eq(blocks[0].ref)
    outer_block.ref.should eq(blocks[1].ref)
    receiver_shorthand_postfix_text(tree, inner_block.span).should eq("&.inner")
    receiver_shorthand_postfix_text(tree, outer_block.span).should eq("&.name")
    [inner_block, outer_block].each_with_index do |block, index|
      block.span.start_byte.should eq(markers[index])
      body = tree.resolve(block.children.first)
      placeholders = tree.nodes.select do |node|
        node.kind.implicit_block_receiver? &&
          receiver_shorthand_postfix_descends_from?(tree, block.children.first, node.ref)
      end
      placeholders.size.should eq(1)
      placeholders.first.span.start_byte.should eq(markers[index] + 1)
      placeholders.first.span.end_byte.should eq(markers[index] + 1)
      body.span.start_byte.should eq(markers[index] + 1)
      body.span.end_byte.should eq(block.span.end_byte)
    end
  end

  it "does not publish malformed postfix block argument layouts" do
    malformed = [
      {"argument-after-block", "values.map(1, &.name, 2)"},
      {"trailing-comma-after-block", "values.map(1, &.name,)"},
      {"separated-amp-dot", "values.map(1, & .name)"},
      {"newline-without-prefix-comma", "values.map(1\n      &.name)"},
      {"newline-after-dot", "values.map(&.\n[0])"},
    ]
    malformed.each do |(label, expression)|
      source = receiver_shorthand_postfix_method_source(expression)
      receiver_shorthand_postfix_assert_not_published!(source, label)
    end
  end

  it "does not publish index writes through the shorthand receiver" do
    {
      {"index-assignment", "values.each(&.[0] = 1)"},
      {"compound-index-assignment", "values.each(&.[0] += 1)"},
      {"property-assignment-after-index", "values.each(&.[0].item = 1)"},
      {"property-compound-assignment-after-index", "values.each(&.[0].item += 1)"},
      {"explicit-index-setter", "values.each(&.[]=(0, 1))"},
    }.each do |(label, expression)|
      source = receiver_shorthand_postfix_method_source(expression)
      receiver_shorthand_postfix_assert_not_published!(source, label)
    end
  end

  it "keeps ordinary fused empty safe indexing outside the shorthand slice" do
    source = receiver_shorthand_postfix_method_source("values[]?")
    receiver_shorthand_postfix_assert_not_published!(source, "ordinary-fused-empty-safe-index")
  end
end
