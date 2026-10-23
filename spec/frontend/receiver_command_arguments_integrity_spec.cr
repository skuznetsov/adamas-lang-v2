require "spec"
require "../spec_helper"

private def receiver_command_integrity_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-command-integrity", "mem://receiver-command-integrity/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_command_integrity_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = receiver_command_integrity_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def receiver_command_integrity_call(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call? && node.call_form.try(&.to_s) == "ReceiverCommandArguments"
  end.not_nil!
end

private def receiver_command_integrity_copy_node(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan,
  children : Array(AdamasV2::NodeRef),
  call_form : AdamasV2::CallForm?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    node.name,
    node.value,
    children,
    call_form,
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

private def receiver_command_integrity_rebuild(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes
  nodes[replacement.ref.index.to_i32] = replacement
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def receiver_command_integrity_rebase_after_extra_close(
  tree : AdamasV2::SyntaxTree,
  insertion_byte : Int64,
) : Tuple(AdamasV2::SourceRevision, AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode))
  original_bytes = tree.revision.bytes
  insertion = insertion_byte.to_i
  forged_bytes = Bytes.new(original_bytes.size + 1)
  insertion.times { |index| forged_bytes[index] = original_bytes[index] }
  forged_bytes[insertion] = ')'.ord.to_u8
  (insertion...original_bytes.size).each do |index|
    forged_bytes[index + 1] = original_bytes[index]
  end

  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-command-integrity", "mem://receiver-command-integrity/extra-close", "root"),
    forged_bytes
  )
  arena = AdamasV2::ArenaId.create(revision, "receiver-command-integrity-extra-close")
  shift_start = ->(offset : Int64) { offset >= insertion_byte ? offset + 1 : offset }
  shift_end = ->(offset : Int64) { offset > insertion_byte ? offset + 1 : offset }
  rebase_span = ->(span : AdamasV2::SourceSpan) do
    AdamasV2::SourceSpan.new(revision, shift_start.call(span.start_byte), shift_end.call(span.end_byte))
  end
  rebase_optional_span = ->(span : AdamasV2::SourceSpan?) do
    span.try { |value| rebase_span.call(value) }
  end

  nodes = tree.nodes.map do |node|
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, rebase_span.call(parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(arena, node.ref.index),
      node.kind,
      rebase_span.call(node.span),
      node.name,
      node.value,
      children,
      node.call_form,
      rebase_optional_span.call(node.name_span),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      rebase_optional_span.call(node.end_span),
      node.integer_literal,
      parameters,
      rebase_optional_span.call(node.header_span)
    )
  end
  {revision, arena, AdamasV2::NodeRef.new(arena, tree.root.index), nodes}
end

private class ReceiverCommandForgedDoOwner
  @arena : AdamasV2::ArenaId
  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(
    @tree : AdamasV2::SyntaxTree,
    @wrapper_ref : AdamasV2::NodeRef,
  )
    @arena = AdamasV2::ArenaId.create(@tree.revision, "receiver-command-forged-do-owner")
    @nodes = [] of AdamasV2::SyntaxNode
  end

  def build : AdamasV2::SyntaxTree
    wrapper = @tree.resolve(@wrapper_ref)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call = @tree.resolve(wrapper.children.first)
    block = @tree.resolve(wrapper.children.last)
    call.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    call.children.size.should eq(2)

    receiver_ref = clone_node(call.children.first)
    argument = @tree.resolve(call.children.last)
    argument_ref = clone_node(argument.ref)
    block_ref = clone_node(block.ref)
    inner_block_span = AdamasV2::SourceSpan.new(@tree.revision, argument.span.start_byte, block.span.end_byte)
    inner_wrapper_ref = append_minimal(
      AdamasV2::SyntaxNodeKind::CallWithBlock,
      inner_block_span,
      [argument_ref, block_ref]
    )
    forged_call_span = AdamasV2::SourceSpan.new(@tree.revision, call.span.start_byte, block.span.end_byte)
    forged_call_ref = append_node(call, forged_call_span, [receiver_ref, inner_wrapper_ref])
    AdamasV2::SyntaxTree.new(@tree.revision, @arena, forged_call_ref, @nodes)
  end

  private def clone_node(ref : AdamasV2::NodeRef) : AdamasV2::NodeRef
    original = @tree.resolve(ref)
    children = original.children.map { |child| clone_node(child) }
    append_node(original, original.span, children)
  end

  private def append_node(
    original : AdamasV2::SyntaxNode,
    span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef),
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref,
      original.kind,
      span,
      original.name,
      original.value,
      children,
      original.call_form,
      original.name_span,
      original.path_is_absolute,
      original.is_struct,
      original.is_abstract,
      original.visibility,
      original.end_span,
      original.integer_literal,
      original.block_parameters,
      original.header_span
    )
    ref
  end

  private def append_minimal(
    kind : AdamasV2::SyntaxNodeKind,
    span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef),
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(ref, kind, span, nil, nil, children)
    ref
  end
end

describe "receiver command argument source integrity" do
  it "authenticates receiver and ordered argument slots from a complete donor" do
    source = "receiver.wait first, second\n"
    tree = receiver_command_integrity_complete!(source, "two-arguments")
    call = receiver_command_integrity_call(tree)
    call.children.size.should eq(3)
    receiver = tree.resolve(call.children.first)
    receiver.kind.call?.should be_true
    receiver.call_form.try(&.to_s).should eq("Implicit")
    receiver.name.should eq("receiver")
    arguments = call.children[1..].map { |ref| tree.resolve(ref) }
    arguments.map(&.name).should eq(["first", "second"])
    arguments.map { |node| String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i]) }
      .should eq(["first", "second"])

    omitted_receiver = receiver_command_integrity_copy_node(
      call,
      call.span,
      [call.children[1], call.children[2]],
      call.call_form
    )
    expect_raises(ArgumentError) { receiver_command_integrity_rebuild(tree, omitted_receiver) }

    receiver_moved_after_argument = receiver_command_integrity_copy_node(
      call,
      call.span,
      [call.children[1], call.children[0], call.children[2]],
      call.call_form
    )
    expect_raises(ArgumentError) { receiver_command_integrity_rebuild(tree, receiver_moved_after_argument) }

    reordered_arguments = receiver_command_integrity_copy_node(
      call,
      call.span,
      [call.children[0], call.children[2], call.children[1]],
      call.call_form
    )
    expect_raises(ArgumentError) { receiver_command_integrity_rebuild(tree, reordered_arguments) }
  end

  it "rejects argument spans or call forms that borrow the wrong source bytes" do
    source = "receiver.wait first, second\n"
    tree = receiver_command_integrity_complete!(source, "source-ownership")
    call = receiver_command_integrity_call(tree)
    first = tree.resolve(call.children[1])
    second = tree.resolve(call.children[2])
    borrowed_span = AdamasV2::SourceSpan.new(tree.revision, second.span.start_byte, second.span.end_byte)
    borrowed_first = receiver_command_integrity_copy_node(first, borrowed_span, first.children, first.call_form)
    expect_raises(ArgumentError) { receiver_command_integrity_rebuild(tree, borrowed_first) }

    parenthesized_form = receiver_command_integrity_copy_node(
      call,
      call.span,
      call.children,
      AdamasV2::CallForm::ReceiverParenthesized
    )
    expect_raises(ArgumentError) { receiver_command_integrity_rebuild(tree, parenthesized_form) }
  end

  it "rejects a do block forged onto the final receiver-command argument" do
    source = "receiver.wait argument do |item|\n  item\nend\n"
    tree = receiver_command_integrity_complete!(source, "do-owner")
    wrapper = tree.resolve(tree.root)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    owner = tree.resolve(wrapper.children.first)
    owner.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    tree.resolve(wrapper.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Block)

    expect_raises(ArgumentError) do
      ReceiverCommandForgedDoOwner.new(tree, wrapper.ref).build
    end
  end

  it "does not treat an unmatched closer as horizontal do-block attachment trivia" do
    source = "receiver.wait argument do |item|\n  item\nend\n"
    tree = receiver_command_integrity_complete!(source, "extra-close-before-do")
    wrapper = tree.resolve(tree.root)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    call = tree.resolve(wrapper.children.first)
    block = tree.resolve(wrapper.children.last)
    tree.revision.byte_at(call.span.end_byte).should eq(' '.ord.to_u8)
    tree.revision.byte_at(block.span.start_byte).should eq('d'.ord.to_u8)

    revision, arena, root, nodes = receiver_command_integrity_rebase_after_extra_close(tree, call.span.end_byte)
    forged_wrapper = nodes[root.index.to_i32]
    forged_call = nodes[forged_wrapper.children.first.index.to_i32]
    forged_block = nodes[forged_wrapper.children.last.index.to_i32]
    forged_call.span.end_byte.should eq(call.span.end_byte)
    forged_block.span.start_byte.should eq(block.span.start_byte + 1)
    revision.byte_at(forged_call.span.end_byte).should eq(')'.ord.to_u8)
    revision.byte_at(forged_block.span.start_byte).should eq('d'.ord.to_u8)

    expect_raises(
      ArgumentError,
      "CallWithBlock requires one source-owned Call and Block with exact delimiter spans and no metadata"
    ) { AdamasV2::SyntaxTree.new(revision, arena, root, nodes) }
  end
end
