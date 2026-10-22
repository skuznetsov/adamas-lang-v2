require "spec"
require "../spec_helper"

# The block_parameter_parser row retired with the shared parser. The remaining
# historical Pin rows came from empty_typed_hash_parser.cr,
# empty_typed_array_parser.cr, and case_parser.cr. Keep their call-block owner
# shapes as small fixed fixtures rather than binding this syntax check to live
# implementation-file bytes or capture ordinals.
private RECEIVER_CALL_BLOCK_FRONTIER_FIXTURES = [
  {
    label:  "empty-typed-hash-owner",
    source: "class EmptyTypedHashFrontierProbe\n" +
            "  def parse(opening)\n" +
            "    @session.with_nesting(opening.span, \"empty typed hash\") do\n" +
            "      @session.consume_item\n" +
            "    end\n" +
            "  end\n" +
            "end\n",
    expected_calls: [
      {
        "@session.with_nesting(opening.span, \"empty typed hash\")",
        "with_nesting",
        3,
        AdamasV2::SyntaxNodeKind::Call,
        "@session.consume_item",
      },
    ],
  },
  {
    label:  "empty-typed-array-owner",
    source: "class EmptyTypedArrayFrontierProbe\n" +
            "  def parse(opening)\n" +
            "    @session.with_scan_decision(LexScanDecision::EmptyTypedArray) do\n" +
            "      @session.with_nesting(opening.span, \"empty typed array\") do\n" +
            "        @session.consume_item\n" +
            "      end\n" +
            "    end\n" +
            "  end\n" +
            "end\n",
    expected_calls: [
      {
        "@session.with_scan_decision(LexScanDecision::EmptyTypedArray)",
        "with_scan_decision",
        2,
        AdamasV2::SyntaxNodeKind::CallWithBlock,
        "@session.with_nesting(opening.span, \"empty typed array\") do\n" +
        "        @session.consume_item\n" +
        "      end",
      },
      {
        "@session.with_nesting(opening.span, \"empty typed array\")",
        "with_nesting",
        3,
        AdamasV2::SyntaxNodeKind::Call,
        "@session.consume_item",
      },
    ],
  },
  {
    label:  "case-owner",
    source: "class CaseParserFrontierProbe\n" +
            "  def parse(keyword)\n" +
            "    @session.with_nesting(keyword.span, \"case\") do\n" +
            "      @session.consume_item\n" +
            "    end\n" +
            "  end\n" +
            "end\n",
    expected_calls: [
      {
        "@session.with_nesting(keyword.span, \"case\")",
        "with_nesting",
        3,
        AdamasV2::SyntaxNodeKind::Call,
        "@session.consume_item",
      },
    ],
  },
]

private def receiver_parenthesized_block_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "receiver-parenthesized-call-block-spec",
      "mem://receiver-parenthesized-call-block/#{label}",
      "root"
    ),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_parenthesized_block_source_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  bytes = revision.bytes
  String.new(bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def receiver_parenthesized_block_assert_frontier_fixture!(
  result : AdamasV2::ParseResult,
  expected_calls : Array(Tuple(String, String, Int32, AdamasV2::SyntaxNodeKind, String)),
) : Nil
  tree = result.tree.not_nil!
  wrappers = tree.nodes.select(&.kind.call_with_block?).sort_by { |node| node.span.start_byte }
  wrappers.size.should eq(expected_calls.size)

  wrappers.each_with_index do |wrapper, index|
    expected_call_source, expected_name, expected_child_count, expected_body_kind, expected_body_source = expected_calls[index]
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    block = tree.resolve(wrapper.children.last)

    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    call.name.should eq(expected_name)
    call.children.size.should eq(expected_child_count)
    call.name_span.should_not be_nil
    receiver_parenthesized_block_source_text(result.revision, call.name_span.not_nil!).should eq(expected_name)
    receiver_parenthesized_block_source_text(result.revision, call.span).should eq(expected_call_source)

    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    wrapper.children.should eq([call.ref, block.ref])
    wrapper.span.start_byte.should eq(call.span.start_byte)
    wrapper.span.end_byte.should eq(block.span.end_byte)
    block.span.start_byte.should be > call.span.end_byte
    block_start = block.span.start_byte
    bytes = result.revision.bytes
    String.new(bytes[block_start.to_i...(block_start.to_i + 2)]).should eq("do")
    block.end_span.should_not be_nil
    receiver_parenthesized_block_source_text(result.revision, block.end_span.not_nil!).should eq("end")
    block.end_span.not_nil!.end_byte.should eq(block.span.end_byte)

    block.children.size.should eq(1)
    body = tree.resolve(block.children.first)
    body.kind.should eq(expected_body_kind)
    receiver_parenthesized_block_source_text(result.revision, body.span).should eq(expected_body_source)
  end
end

private def receiver_parenthesized_block_complete!(
  source : String,
  label : String,
) : AdamasV2::ParseResult
  result = receiver_parenthesized_block_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.start_byte}..#{issue.range.end_byte}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.should_not be_nil
  result
end

private def receiver_parenthesized_block_assert_shape!(
  result : AdamasV2::ParseResult,
  expected_call_source : String,
  expected_call_name : String,
  expected_call_child_count : Int32,
) : {AdamasV2::SyntaxNode, AdamasV2::SyntaxNode, AdamasV2::SyntaxTree}
  tree = result.tree.not_nil!
  wrappers = tree.nodes.select(&.kind.call_with_block?)
  wrappers.size.should eq(1)
  wrapper = wrappers.first
  wrapper.children.size.should eq(2)

  call = tree.resolve(wrapper.children.first)
  block = tree.resolve(wrapper.children.last)
  call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
  call.name.should eq(expected_call_name)
  call.children.size.should eq(expected_call_child_count)
  call.name_span.should_not be_nil
  receiver_parenthesized_block_source_text(result.revision, call.name_span.not_nil!).should eq(expected_call_name)
  receiver_parenthesized_block_source_text(result.revision, call.span).should eq(expected_call_source)

  block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
  wrapper.children.should eq([call.ref, block.ref])
  wrapper.span.start_byte.should eq(call.span.start_byte)
  wrapper.span.end_byte.should eq(block.span.end_byte)
  block.span.start_byte.should be > call.span.end_byte
  block_start = block.span.start_byte
  block_bytes = result.revision.bytes
  String.new(block_bytes[block_start.to_i...(block_start.to_i + 2)]).should eq("do")
  block.end_span.should_not be_nil
  receiver_parenthesized_block_source_text(result.revision, block.end_span.not_nil!).should eq("end")
  block.end_span.not_nil!.end_byte.should eq(block.span.end_byte)

  {call, block, tree}
end

private def receiver_parenthesized_block_assert_nested_implicit_loop!(result : AdamasV2::ParseResult) : Nil
  tree = result.tree.not_nil!
  wrappers = tree.nodes.select(&.kind.call_with_block?)
  wrappers.size.should eq(2)

  outer = wrappers.find do |wrapper|
    call = tree.resolve(wrapper.children.first)
    call.kind == AdamasV2::SyntaxNodeKind::Call && call.name == "work"
  end.not_nil!
  outer.children.size.should eq(2)
  outer_call = tree.resolve(outer.children.first)
  outer_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
  outer_call.name.should eq("work")
  outer_call.children.size.should eq(1)
  receiver = tree.resolve(outer_call.children.first)
  receiver.kind.instance_variable?.should be_true
  receiver.name.should eq("@receiver")

  outer_block = tree.resolve(outer.children.last)
  outer_block.kind.block?.should be_true
  outer_block.children.size.should eq(1)
  outer_block.end_span.should_not be_nil
  receiver_parenthesized_block_source_text(result.revision, outer_block.end_span.not_nil!).should eq("end")

  inner = tree.resolve(outer_block.children.first)
  inner.kind.call_with_block?.should be_true
  inner.children.size.should eq(2)
  inner_call = tree.resolve(inner.children.first)
  inner_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  inner_call.call_form.should eq(AdamasV2::CallForm::Implicit)
  inner_call.name.should eq("loop")
  inner_call.children.should be_empty

  inner_block = tree.resolve(inner.children.last)
  inner_block.kind.block?.should be_true
  inner_block.children.size.should eq(1)
  inner_block.end_span.should_not be_nil
  receiver_parenthesized_block_source_text(result.revision, inner_block.end_span.not_nil!).should eq("end")
  value = tree.resolve(inner_block.children.first)
  value.kind.number_literal?.should be_true
  receiver_parenthesized_block_source_text(result.revision, value.span).should eq("1")
end

private def receiver_parenthesized_block_assert_parameter_and_body!(
  result : AdamasV2::ParseResult,
  block : AdamasV2::SyntaxNode,
) : Nil
  block.block_parameters.map(&.name).should eq(["item"])
  block.header_span.should_not be_nil
  receiver_parenthesized_block_source_text(result.revision, block.header_span.not_nil!).should eq("|item|")
  parameter = block.block_parameters.first
  receiver_parenthesized_block_source_text(result.revision, parameter.name_span).should eq("item")

  body = block.children.map { |ref| result.tree.not_nil!.resolve(ref) }
  body.map(&.kind).should eq([
    AdamasV2::SyntaxNodeKind::Var,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
  ])
  body.map { |node| receiver_parenthesized_block_source_text(result.revision, node.span) }.should eq(["item", "7"])
  body[0].span.end_byte.should be <= body[1].span.start_byte
end

private def receiver_parenthesized_block_unsupported_at_do!(
  source : String,
  label : String,
  prefix_before_do : String,
  expected_message : String,
) : Nil
  result = receiver_parenthesized_block_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  issue.message.should eq(expected_message)

  marker = "#{prefix_before_do}do"
  do_start = source.index(marker).not_nil! + prefix_before_do.bytesize
  issue.range.start_byte.should eq(do_start.to_i64)
  issue.range.end_byte.should eq((do_start + 2).to_i64)
  bytes = result.revision.bytes
  String.new(bytes[do_start...do_start + 2]).should eq("do")
end

private def receiver_parenthesized_block_copy_node(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan,
  children : Array(AdamasV2::NodeRef),
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def receiver_parenthesized_block_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes
  nodes[replacement.ref.index.to_i32] = replacement
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def receiver_parenthesized_block_predicate_node(
  kind : AdamasV2::SyntaxNodeKind,
  form : AdamasV2::CallForm?,
) : AdamasV2::SyntaxNode
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-call-block-predicate", "mem://receiver-call-block-predicate", "root"),
    "x".to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "receiver-call-block-predicate")
  AdamasV2::SyntaxNode.new(
    AdamasV2::NodeRef.new(arena, 0_i64),
    kind,
    AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
    "x",
    nil,
    [] of AdamasV2::NodeRef,
    form
  )
end

describe "parenthesized receiver call-attached do blocks" do
  it "preserves an empty-argument receiver call, the direct Block child, and parameter source spans" do
    source = "class ReceiverParenthesizedCallBlockProbe\n  def run\n    @receiver.work() do |item|\n      item\n      7\n    end\n  end\nend\n"
    result = receiver_parenthesized_block_complete!(source, "empty-parenthesized-receiver")
    call, block, _tree = receiver_parenthesized_block_assert_shape!(
      result,
      "@receiver.work()",
      "work",
      1
    )
    call.span.start_byte.should eq(source.index("@receiver.work()").not_nil!.to_i64)
    receiver_parenthesized_block_assert_parameter_and_body!(result, block)
  end

  it "preserves nonempty arguments on an explicitly parenthesized receiver" do
    source = "class ReceiverParenthesizedCallBlockProbe\n  def run\n    @receiver.work(1) do |item|\n      item\n      7\n    end\n  end\nend\n"
    result = receiver_parenthesized_block_complete!(source, "nonempty-parenthesized-receiver")
    call, block, tree = receiver_parenthesized_block_assert_shape!(
      result,
      "@receiver.work(1)",
      "work",
      2
    )
    argument = tree.resolve(call.children.last)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    receiver_parenthesized_block_source_text(result.revision, argument.span).should eq("1")
    receiver_parenthesized_block_assert_parameter_and_body!(result, block)
  end

  it "preserves chained parenthesized receiver calls and ordered multi-statement block bodies" do
    source = "class ReceiverParenthesizedCallBlockProbe\n  def run\n    @receiver.scope(1).work() do |item|\n      item\n      7\n    end\n  end\nend\n"
    result = receiver_parenthesized_block_complete!(source, "chained-parenthesized-receivers")
    outer, block, tree = receiver_parenthesized_block_assert_shape!(
      result,
      "@receiver.scope(1).work()",
      "work",
      1
    )
    inner = tree.resolve(outer.children.first)
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    inner.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    inner.name.should eq("scope")
    inner.children.size.should eq(2)
    receiver_parenthesized_block_source_text(result.revision, inner.span).should eq("@receiver.scope(1)")
    receiver_parenthesized_block_assert_parameter_and_body!(result, block)
  end

  it "keeps the shared call-block owner predicate closed over exactly two call forms" do
    forms = [
      AdamasV2::CallForm::Operator,
      AdamasV2::CallForm::Implicit,
      AdamasV2::CallForm::ParenthesizedDirect,
      AdamasV2::CallForm::ImplicitArguments,
      AdamasV2::CallForm::NominalProperty,
      AdamasV2::CallForm::Receiver,
      AdamasV2::CallForm::ReceiverParenthesized,
      AdamasV2::CallForm::ReceiverParenthesizedShorthand,
      AdamasV2::CallForm::IndexRead,
      AdamasV2::CallForm::IndexReadSafe,
      AdamasV2::CallForm::IndexWrite,
    ]
    forms.size.should eq(11)
    forms.each do |form|
      expected = form == AdamasV2::CallForm::Receiver || form == AdamasV2::CallForm::ReceiverParenthesized
      receiver_parenthesized_block_predicate_node(AdamasV2::SyntaxNodeKind::Call, form)
        .receiver_call_block_owner?.should eq(expected)
    end

    receiver_parenthesized_block_predicate_node(AdamasV2::SyntaxNodeKind::Call, nil)
      .receiver_call_block_owner?.should be_false
    {
      AdamasV2::CallForm::Receiver,
      AdamasV2::CallForm::ReceiverParenthesized,
    }.each do |form|
      receiver_parenthesized_block_predicate_node(AdamasV2::SyntaxNodeKind::Block, form)
        .receiver_call_block_owner?.should be_false
    end
  end

  it "parses compact historical do-owner fixtures with owned calls and bodies" do
    RECEIVER_CALL_BLOCK_FRONTIER_FIXTURES.each do |fixture|
      result = receiver_parenthesized_block_complete!(fixture[:source], fixture[:label])
      receiver_parenthesized_block_assert_frontier_fixture!(result, fixture[:expected_calls])
    end
  end

  it "attaches a do block to a parenthesized direct call inside a method" do
    source = "class DirectCallBlockProbe\n  def run\n    helper() do\n      1\n    end\n  end\nend\n"
    result = receiver_parenthesized_block_complete!(source, "parenthesized-direct-call")
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.name.should eq("helper")
    call.children.should be_empty
    call.name_span.should_not be_nil
    receiver_parenthesized_block_source_text(result.revision, call.name_span.not_nil!).should eq("helper")

    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.should be_empty
    block.children.size.should eq(1)
    value = tree.resolve(block.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    receiver_parenthesized_block_source_text(result.revision, value.span).should eq("1")
    block.end_span.should_not be_nil
    receiver_parenthesized_block_source_text(result.revision, block.end_span.not_nil!).should eq("end")
    wrapper.span.start_byte.should eq(call.span.start_byte)
    wrapper.span.end_byte.should eq(block.span.end_byte)
    receiver_parenthesized_block_source_text(result.revision, wrapper.span).should eq("helper() do\n      1\n    end")
  end

  it "rejects the receiver-shorthand path before call-form admission" do
    source = "class ReceiverShorthandBlockProbe\n  def run\n    @receiver.map(&.positive?) do\n      1\n    end\n  end\nend\n"
    receiver_parenthesized_block_unsupported_at_do!(
      source,
      "receiver-shorthand-before-call-form",
      "@receiver.map(&.positive?) ",
      "call blocks after receiver shorthand are outside the method expression slice"
    )
  end

  it "retains the actual Case subject false-slot guard" do
    source = "class CaseSubjectCallBlockProbe\n  def run\n    case client.run() do\n      1\n    end\n  end\nend\n"
    receiver_parenthesized_block_unsupported_at_do!(
      source,
      "case-subject-call-block-slot",
      "case client.run() ",
      "call blocks are outside this expression slot"
    )
  end

  it "admits a childless implicit loop block inside an admitted receiver block" do
    source = "class NestedLoopBlockProbe\n  def run : Int32\n    @receiver.work() do\n      loop do\n        1\n      end\n    end\n  end\nend\n"
    result = receiver_parenthesized_block_complete!(source, "nested-implicit-loop-call-block")
    receiver_parenthesized_block_assert_nested_implicit_loop!(result)
  end

  it "rejects forged wrapper order, Block token ownership, and source-revision rebinding" do
    source = "class ForgedReceiverCallBlockProbe\n  def run\n    @receiver.work() do |item|\n      item\n      7\n    end\n  end\nend\n"
    result = receiver_parenthesized_block_complete!(source, "source-guard-base")
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    block = tree.resolve(wrapper.children.last)

    expect_raises(ArgumentError) do
      receiver_parenthesized_block_rebuild_tree(
        tree,
        receiver_parenthesized_block_copy_node(
          wrapper,
          wrapper.span,
          [wrapper.children.last, wrapper.children.first]
        )
      )
    end

    forged_block_span = AdamasV2::SourceSpan.new(
      tree.revision,
      block.span.start_byte + 1,
      block.span.end_byte
    )
    expect_raises(ArgumentError) do
      receiver_parenthesized_block_rebuild_tree(
        tree,
        receiver_parenthesized_block_copy_node(block, forged_block_span, block.children)
      )
    end

    rebound_revision = AdamasV2::SourceRevision.capture(tree.revision.unit, tree.revision.bytes)
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(rebound_revision, tree.arena_id, tree.root, tree.nodes)
    end
  end
end
