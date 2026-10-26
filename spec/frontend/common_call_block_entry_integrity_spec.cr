require "spec"
require "../spec_helper"

private def common_call_block_integrity_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-call-block-integrity-spec", "mem://call-block-integrity/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_call_block_integrity_clone(
  donor : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  nodes : Array(AdamasV2::SyntaxNode),
  remapped : Hash(Int32, AdamasV2::NodeRef),
  ref : AdamasV2::NodeRef,
) : AdamasV2::NodeRef
  old_index = ref.index.to_i32
  return remapped[old_index] if remapped.has_key?(old_index)

  node = donor.resolve(ref)
  children = node.children.map { |child| common_call_block_integrity_clone(donor, revision, arena, nodes, remapped, child) }
  copy_span = ->(old : AdamasV2::SourceSpan?) { old.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte, value.end_byte) } }
  new_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(
    new_ref, node.kind, AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte),
    node.name, node.value, children,
    call_form: node.call_form, name_span: copy_span.call(node.name_span),
    end_span: copy_span.call(node.end_span), integer_literal: node.integer_literal
  )
  remapped[old_index] = new_ref
end

private def common_call_block_integrity_candidate
  donor_source = "class Host\n  def nested\n    1\n  end\nend\n"
  donor_result = common_call_block_integrity_parse(donor_source, "nominal-method-donor")
  donor_result.status.should eq(AdamasV2::ParseStatus::Complete), donor_result.issue.try(&.message)
  donor = donor_result.tree.not_nil!
  AdamasV2::SyntaxTree.new(donor.revision, donor.arena_id, donor.root, donor.nodes)
    .nodes.count(&.kind.method_def?).should eq(1)

  source = "consume do\n  def nested\n    1\n  end\nend\n"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-call-block-integrity-spec", "mem://call-block-integrity/nested-method", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "nested-method-under-call-block")
  nodes = [] of AdamasV2::SyntaxNode
  method = donor.nodes.find(&.kind.method_def?).not_nil!
  method_ref = common_call_block_integrity_clone(donor, revision, arena, nodes, {} of Int32 => AdamasV2::NodeRef, method.ref)

  call_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  call_span = AdamasV2::SourceSpan.new(revision, 0_i64, 7_i64)
  nodes << AdamasV2::SyntaxNode.new(call_ref, AdamasV2::SyntaxNodeKind::Call, call_span, "consume", nil,
    ([] of AdamasV2::NodeRef), AdamasV2::CallForm::Implicit, call_span)
  block_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  block_end = source.rindex("end").not_nil!.to_i64
  block_end_span = AdamasV2::SourceSpan.new(revision, block_end, block_end + 3)
  nodes << AdamasV2::SyntaxNode.new(block_ref, AdamasV2::SyntaxNodeKind::Block,
    AdamasV2::SourceSpan.new(revision, source.index("do").not_nil!.to_i64, block_end + 3), nil, nil,
    [method_ref], end_span: block_end_span)
  wrapper_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
  nodes << AdamasV2::SyntaxNode.new(wrapper_ref, AdamasV2::SyntaxNodeKind::CallWithBlock,
    AdamasV2::SourceSpan.new(revision, 0_i64, block_end + 3), nil, nil, [call_ref, block_ref])
  {revision, arena, wrapper_ref, nodes}
end

describe "public CallWithBlock source ownership" do
  it "accepts the parser-produced root do/end wrapper geometry" do
    source = "consume do\n  1\nend\n"
    result = common_call_block_integrity_parse(source, "root-wrapper-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.resolve(tree.root)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    wrapper.children.size.should eq(2)
    wrapper.span.start_byte.should eq(0_i64)
    wrapper.span.end_byte.should eq(18_i64)

    call = tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::Implicit)
    call.name.should eq("consume")
    call.span.start_byte.should eq(0_i64)
    call.span.end_byte.should eq(7_i64)
    call.name_span.not_nil!.start_byte.should eq(0_i64)
    call.name_span.not_nil!.end_byte.should eq(7_i64)

    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.span.start_byte.should eq(8_i64)
    block.span.end_byte.should eq(18_i64)
    block.end_span.not_nil!.start_byte.should eq(15_i64)
    block.end_span.not_nil!.end_byte.should eq(18_i64)
    block.block_parameters.should be_empty
    block.children.size.should eq(1)
    body = tree.resolve(block.children.first)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    body.span.start_byte.should eq(13_i64)
    body.span.end_byte.should eq(14_i64)
  end

  it "rejects a source-authentic BlockArgument without its owning Call" do
    source = "class Host\n  def run(handler)\n    consume(&handler)\n  end\nend\n"
    result = common_call_block_integrity_parse(source, "block-argument-root-owner")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    donor = result.tree.not_nil!
    AdamasV2::SyntaxTree.new(donor.revision, donor.arena_id, donor.root, donor.nodes)
      .nodes.count { |node| node.kind.to_s == "BlockArgument" }.should eq(1)

    block_argument = donor.nodes.find { |node| node.kind.to_s == "BlockArgument" }.not_nil!
    arena = AdamasV2::ArenaId.create(donor.revision, "detached-block-argument-root")
    nodes = [] of AdamasV2::SyntaxNode
    root = common_call_block_integrity_clone(
      donor, donor.revision, arena, nodes, {} of Int32 => AdamasV2::NodeRef, block_argument.ref
    )

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(donor.revision, arena, root, nodes)
    end
    error.message.not_nil!.includes?("BlockArgument").should be_true
  end

  it "rejects a BlockArgument wrapper moved off its authored ampersand" do
    source = "class Host\n  def run(handler)\n    consume(&handler)\n  end\nend\n"
    result = common_call_block_integrity_parse(source, "block-argument-marker-span")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find { |node| node.kind.to_s == "BlockArgument" }.not_nil!
    forged_nodes = tree.nodes
    index = wrapper.ref.index.to_i32
    moved_span = AdamasV2::SourceSpan.new(tree.revision, wrapper.span.start_byte + 1, wrapper.span.end_byte)
    forged_nodes[index] = AdamasV2::SyntaxNode.new(
      wrapper.ref,
      wrapper.kind,
      moved_span,
      wrapper.name,
      wrapper.value,
      wrapper.children
    )

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, forged_nodes)
    end
  end

  it "replays bound-local classification inside the block argument expression" do
    source = "class Host\n  def run(handler)\n    consume(&handler)\n  end\nend\n"
    result = common_call_block_integrity_parse(source, "block-argument-bound-local")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find { |node| node.kind.to_s == "BlockArgument" }.not_nil!
    operand = tree.resolve(wrapper.children.first)
    operand.kind.var?.should be_true
    operand.name.should eq("handler")

    forged_nodes = tree.nodes
    index = operand.ref.index.to_i32
    forged_nodes[index] = AdamasV2::SyntaxNode.new(
      operand.ref,
      AdamasV2::SyntaxNodeKind::Call,
      operand.span,
      "handler",
      nil,
      ([] of AdamasV2::NodeRef),
      AdamasV2::CallForm::Implicit,
      operand.span
    )
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, forged_nodes)
    end
    error.message.not_nil!.includes?("implicit Call for bound local handler must be a Var").should be_true
  end

  it "rejects a source-shaped receiver-free MethodDef under a callback Block" do
    revision, arena, root, nodes = common_call_block_integrity_candidate
    error = expect_raises(ArgumentError) { AdamasV2::SyntaxTree.new(revision, arena, root, nodes) }
    error.message.should eq("receiver-free MethodDef must be a root definition or a nominal body member")
  end

  it "preserves the admitted root receiver-free untyped MethodDef owner" do
    source = "def add(x, y)\n  x + y\nend\n\nadd(1, 2)\n"
    result = common_call_block_integrity_parse(source, "root-untyped-method-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    root.children.size.should eq(2)
    method = tree.resolve(root.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.children.size.should eq(2)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    tree.resolve(method.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  end

  it "preserves a sole-root receiver-free untyped MethodDef" do
    source = "def standalone\n  1\nend\n"
    result = common_call_block_integrity_parse(source, "sole-root-untyped-method")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    root.children.size.should eq(2)
    tree.resolve(root.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    tree.resolve(root.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  end

  it "preserves root visibility wrappers around receiver-free methods" do
    cases = [
      {"private def hidden\n  1\nend\n", true},
      {"protected def guarded\n  1\nend\nguarded\n", false},
    ] of Tuple(String, Bool)

    cases.each_with_index do |(source, wrapper_is_root), index|
      result = common_call_block_integrity_parse(source, "root-visibility-method-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      root = tree.resolve(tree.root)
      wrapper = if wrapper_is_root
                  root.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
                  root
                else
                  root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
                  tree.resolve(root.children.first)
                end
      wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
      wrapper.children.size.should eq(1)
      method = tree.resolve(wrapper.children.first)
      method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
      method.children.size.should eq(2)
    end
  end

  it "keeps callback parameters local and restores the outer name state" do
    source = "item.consume(item) do |item|\n  item\nend\nitem\n"
    result = common_call_block_integrity_parse(source, "parameter-scope")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call = tree.resolve(wrapper.children.first)
    call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    tree.resolve(call.children.first).call_form.should eq(AdamasV2::CallForm::Implicit)
    tree.resolve(call.children.last).call_form.should eq(AdamasV2::CallForm::Implicit)
    block = tree.resolve(wrapper.children.last)
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(1)
    tree.resolve(block.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    root = tree.resolve(tree.root)
    root.children.size.should eq(2)
    after = tree.resolve(root.children.last)
    after.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    after.call_form.should eq(AdamasV2::CallForm::Implicit)
    after.name.should eq("item")
  end
end
