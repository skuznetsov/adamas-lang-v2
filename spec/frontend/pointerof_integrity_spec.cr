require "spec"
require "../spec_helper"

private def pointerof_integrity_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("pointerof-integrity", "mem://pointerof-integrity/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def pointerof_integrity_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = pointerof_integrity_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def pointerof_integrity_pointer(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  nodes = tree.nodes.select { |node| node.kind.to_s == "PointerOf" }
  nodes.size.should eq(1)
  nodes.first
end

private def pointerof_integrity_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def pointerof_integrity_copy(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
  name : String? = node.name,
  value : String? = node.value,
  call_form : AdamasV2::CallForm? = node.call_form,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    name,
    value,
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
    node.header_span,
    node.multi_assignment_layout
  )
end

private def pointerof_integrity_replace(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.dup
  nodes[replacement.ref.index.to_i32] = replacement
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def pointerof_integrity_manual_two_operand_tree : Tuple(AdamasV2::SourceRevision, AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode))
  source = "pointerof(1, 2)\n"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("pointerof-integrity", "mem://pointerof-integrity/two-operands", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "pointerof-integrity-two-operands")
  first_start = source.index('1').not_nil!.to_i64
  second_start = source.index('2').not_nil!.to_i64
  pointer_end = source.index('\n').not_nil!.to_i64
  first_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  second_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  pointer_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  nodes = [
    AdamasV2::SyntaxNode.new(
      first_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, first_start, first_start + 1),
      nil,
      "1",
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal)
    ),
    AdamasV2::SyntaxNode.new(
      second_ref,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SourceSpan.new(revision, second_start, second_start + 1),
      nil,
      "2",
      [] of AdamasV2::NodeRef,
      integer_literal: AdamasV2::IntegerLiteralPayload.new("2", 2_i64, AdamasV2::IntegerLiteralKind::Decimal)
    ),
    AdamasV2::SyntaxNode.new(
      pointer_ref,
      AdamasV2::SyntaxNodeKind::PointerOf,
      AdamasV2::SourceSpan.new(revision, 0_i64, pointer_end),
      nil,
      nil,
      [first_ref, second_ref]
    ),
  ]
  {revision, arena, pointer_ref, nodes}
end

private def pointerof_integrity_manual_zero_operand_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
) : Tuple(AdamasV2::SourceRevision, AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode))
  original = pointerof_integrity_pointer(tree)
  arena = AdamasV2::ArenaId.create(tree.revision, "pointerof-integrity-#{label}")
  root = AdamasV2::NodeRef.new(arena, 0_i64)
  node = AdamasV2::SyntaxNode.new(
    root,
    AdamasV2::SyntaxNodeKind::PointerOf,
    original.span,
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  {tree.revision, arena, root, [node]}
end

private def pointerof_integrity_manual_foreign_operand_tree(
  tree : AdamasV2::SyntaxTree,
) : Tuple(AdamasV2::SourceRevision, AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode))
  original = pointerof_integrity_pointer(tree)
  call = tree.resolve(original.children.first)
  call.kind.call?.should be_true
  borrowed = tree.resolve(call.children.first)
  borrowed.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

  arena = AdamasV2::ArenaId.create(tree.revision, "pointerof-integrity-foreign-operand")
  borrowed_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  root = AdamasV2::NodeRef.new(arena, 1_i64)
  borrowed_node = AdamasV2::SyntaxNode.new(
    borrowed_ref,
    borrowed.kind,
    borrowed.span,
    borrowed.name,
    borrowed.value,
    [] of AdamasV2::NodeRef,
    integer_literal: borrowed.integer_literal
  )
  pointer = AdamasV2::SyntaxNode.new(
    root,
    AdamasV2::SyntaxNodeKind::PointerOf,
    original.span,
    nil,
    nil,
    [borrowed_ref]
  )
  {tree.revision, arena, root, [borrowed_node, pointer]}
end

private def pointerof_integrity_manual_extra_close_tree(
  tree : AdamasV2::SyntaxTree,
) : Tuple(AdamasV2::SourceRevision, AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode))
  original = pointerof_integrity_pointer(tree)
  number = tree.resolve(original.children.first)
  insert_at = original.span.end_byte.to_i
  source = String.new(tree.revision.bytes[0...insert_at]) +
           ")" +
           String.new(tree.revision.bytes[insert_at...tree.revision.bytes.size])
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("pointerof-integrity", "mem://pointerof-integrity/extra-close", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "pointerof-integrity-extra-close")
  number_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  pointer_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  number_node = AdamasV2::SyntaxNode.new(
    number_ref,
    number.kind,
    AdamasV2::SourceSpan.new(revision, number.span.start_byte, number.span.end_byte),
    number.name,
    number.value,
    [] of AdamasV2::NodeRef,
    integer_literal: number.integer_literal
  )
  pointer_node = AdamasV2::SyntaxNode.new(
    pointer_ref,
    AdamasV2::SyntaxNodeKind::PointerOf,
    AdamasV2::SourceSpan.new(revision, original.span.start_byte, original.span.end_byte + 1),
    nil,
    nil,
    [number_ref]
  )
  {revision, arena, pointer_ref, [number_node, pointer_node]}
end

private class PointerOfForgedBlockOwnership
  @arena : AdamasV2::ArenaId
  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@tree : AdamasV2::SyntaxTree)
    @arena = AdamasV2::ArenaId.create(@tree.revision, "pointerof-integrity-block-owner")
    @nodes = [] of AdamasV2::SyntaxNode
  end

  def build : AdamasV2::SyntaxTree
    root = append(@tree.root)
    AdamasV2::SyntaxTree.new(@tree.revision, @arena, root, @nodes)
  end

  private def append(ref : AdamasV2::NodeRef) : AdamasV2::NodeRef
    original = @tree.resolve(ref)
    children = if original.kind.to_s == "PointerOf"
                 wrapper = @tree.resolve(original.children.first)
                 wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
                 wrapper.children.map { |child| append(child) }
               else
                 original.children.map { |child| append(child) }
               end
    new_ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      new_ref,
      original.kind,
      original.span,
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
      original.header_span,
      original.multi_assignment_layout
    )
    new_ref
  end
end

describe "PointerOf immutable source integrity" do
  it "requires one exact keyword-to-close wrapper span" do
    tree = pointerof_integrity_complete!("pointerof(1)\n", "valid-delimiters")
    pointer = pointerof_integrity_pointer(tree)
    pointerof_integrity_text(tree, pointer).should eq("pointerof(1)")

    wrong_start = pointerof_integrity_copy(
      pointer,
      AdamasV2::SourceSpan.new(tree.revision, pointer.span.start_byte + 1, pointer.span.end_byte)
    )
    error = expect_raises(ArgumentError) do
      pointerof_integrity_replace(tree, wrong_start)
    end
    error.message.should eq("PointerOf requires one source-authenticated expression operand and no metadata")

    missing_close = pointerof_integrity_copy(
      pointer,
      AdamasV2::SourceSpan.new(tree.revision, pointer.span.start_byte, pointer.span.end_byte - 1)
    )
    error = expect_raises(ArgumentError) do
      pointerof_integrity_replace(tree, missing_close)
    end
    error.message.should eq("PointerOf requires one source-authenticated expression operand and no metadata")
  end

  it "rejects zero and multiple operands on otherwise complete arenas" do
    zero_tree = pointerof_integrity_complete!("pointerof(1)\n", "zero-operand-donor")
    revision, arena, root, nodes = pointerof_integrity_manual_zero_operand_tree(zero_tree, "zero-operand")
    error = expect_raises(ArgumentError) { AdamasV2::SyntaxTree.new(revision, arena, root, nodes) }
    error.message.should eq("PointerOf requires one source-authenticated expression operand and no metadata")

    revision, arena, root, nodes = pointerof_integrity_manual_two_operand_tree
    error = expect_raises(ArgumentError) { AdamasV2::SyntaxTree.new(revision, arena, root, nodes) }
    error.message.should eq("PointerOf requires one source-authenticated expression operand and no metadata")
  end

  it "rejects unrelated payload and call metadata" do
    tree = pointerof_integrity_complete!("pointerof(1)\n", "metadata-donor")
    pointer = pointerof_integrity_pointer(tree)
    forgeries = [
      pointerof_integrity_copy(pointer, name: "not-pointerof"),
      pointerof_integrity_copy(pointer, value: "1"),
      pointerof_integrity_copy(pointer, call_form: AdamasV2::CallForm::Operator),
    ]
    forgeries.each do |forged|
      error = expect_raises(ArgumentError) { pointerof_integrity_replace(tree, forged) }
      error.message.should eq("PointerOf requires one source-authenticated expression operand and no metadata")
    end
  end

  it "rejects a child whose source bytes are not the complete operand" do
    tree = pointerof_integrity_complete!("pointerof(1 + 2)\n", "foreign-operand-donor")
    revision, arena, root, nodes = pointerof_integrity_manual_foreign_operand_tree(tree)
    error = expect_raises(ArgumentError) { AdamasV2::SyntaxTree.new(revision, arena, root, nodes) }
    error.message.should eq("PointerOf requires one source-authenticated expression operand and no metadata")
  end

  it "rejects a source-rebased wrapper that swallows an extra close" do
    tree = pointerof_integrity_complete!("pointerof(1)\n", "extra-close-donor")
    revision, arena, root, nodes = pointerof_integrity_manual_extra_close_tree(tree)
    String.new(revision.bytes).should eq("pointerof(1))\n")
    error = expect_raises(ArgumentError) { AdamasV2::SyntaxTree.new(revision, arena, root, nodes) }
    error.message.should eq("PointerOf requires one source-authenticated expression operand and no metadata")
  end

  it "keeps the brace block attached to its nested call inside the sole PointerOf operand" do
    source = "class PointerProbe\n  def value\n    pointerof(receiver.wait(ready) { item })\n  end\nend\n"
    tree = pointerof_integrity_complete!(source, "brace-owner-donor")
    pointer = pointerof_integrity_pointer(tree)
    pointer.children.size.should eq(1)
    wrapper = tree.resolve(pointer.children.first)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    block = tree.resolve(wrapper.children.last)
    call.name.should eq("wait")
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    tree.resolve(block.children.first).name.should eq("item")

    error = expect_raises(ArgumentError) do
      PointerOfForgedBlockOwnership.new(tree).build
    end
    error.message.should eq("PointerOf requires one source-authenticated expression operand and no metadata")
  end

  it "rejects malformed extra-close input before publishing a tree" do
    result = pointerof_integrity_parse("pointerof(1))\n", "extra-close-source")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
  end
end
