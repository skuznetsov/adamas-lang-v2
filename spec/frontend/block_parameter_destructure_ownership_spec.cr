require "../spec_helper"

private def block_parameter_ownership_tree(source : String, label : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("block-parameter-ownership", "mem://block-parameter/ownership/#{label}", "root"),
    source.to_slice
  )
  result = AdamasV2::Parser.new(revision).parse
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), detail
  tree = result.tree.not_nil!
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
  tree
end

private def block_parameter_ownership_copy_node(
  node : AdamasV2::SyntaxNode,
  block_parameters : Array(AdamasV2::BlockParameterMetadata) = node.block_parameters,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  call_form : AdamasV2::CallForm? = node.call_form,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, kind, node.span, node.name, node.value, node.children, call_form, node.name_span,
    node.path_is_absolute, node.is_struct, node.is_abstract, node.visibility, node.end_span,
    node.integer_literal, block_parameters, node.header_span, node.multi_assignment_layout,
    node.external_parameter_name, node.float_literal
  )
end

private def block_parameter_ownership_rejects(tree : AdamasV2::SyntaxTree, nodes : Array(AdamasV2::SyntaxNode), label : String) : Nil
  error = expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
  end
  error.message.to_s.should_not be_empty, label
end

private def block_parameter_ownership_nodes_with(
  tree : AdamasV2::SyntaxTree,
  parameters : Array(AdamasV2::BlockParameterMetadata),
) : Array(AdamasV2::SyntaxNode)
  nodes = tree.nodes
  block = nodes.find(&.kind.block?).not_nil!
  nodes[block.ref.index.to_i32] = block_parameter_ownership_copy_node(block, parameters)
  nodes
end

describe "recursive block-parameter source ownership" do
  it "accepts the unchanged recursive tree before applying source forgeries" do
    source = "items.each do |(head, (nested, _))|\n  head\n  nested\nend\n"
    tree = block_parameter_ownership_tree(source, "positive")
    block = tree.nodes.find(&.kind.block?).not_nil!
    parameters = block.block_parameters
    parameters.size.should eq(1)
    outer = parameters.first
    outer.tuple?.should be_true
    outer.named_leaves.map(&.name).should eq(["head", "nested"])
    outer.children.last.tuple?.should be_true
    outer.children.last.children.map(&.name).should eq(["nested", "_"])
    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes).node_count.should eq(tree.node_count)
  end

  it "rejects a same-width group-span shift and reversed recursive children" do
    source = "items.each do |(head, (nested, _))|\n  head\n  nested\nend\n"
    tree = block_parameter_ownership_tree(source, "same-source-attacks")
    block = tree.nodes.find(&.kind.block?).not_nil!
    outer = block.block_parameters.first

    shifted_span = AdamasV2::SourceSpan.new(
      tree.revision,
      outer.source_span.start_byte + 1,
      outer.source_span.end_byte + 1
    )
    shifted_outer = AdamasV2::BlockParameterMetadata.tuple(shifted_span, outer.children)
    block_parameter_ownership_rejects(
      tree,
      block_parameter_ownership_nodes_with(tree, [shifted_outer]),
      "same-width group span no longer owns its opening delimiter"
    )

    nested = outer.children.last
    reversed_nested = AdamasV2::BlockParameterMetadata.tuple(nested.source_span, nested.children.reverse)
    outer_children = outer.children
    outer_children[outer_children.size - 1] = reversed_nested
    reordered_outer = AdamasV2::BlockParameterMetadata.tuple(outer.source_span, outer_children)
    block_parameter_ownership_rejects(
      tree,
      block_parameter_ownership_nodes_with(tree, [reordered_outer]),
      "recursive child order differs from source order"
    )
  end

  it "rejects a nested group span borrowed from another source revision" do
    source = "items.each do |(head, (nested, _))|\n  head\n  nested\nend\n"
    tree = block_parameter_ownership_tree(source, "foreign-nested-span")
    block = tree.nodes.find(&.kind.block?).not_nil!
    outer = block.block_parameters.first
    nested = outer.children.last
    expect_raises(ArgumentError) do
      foreign_revision = AdamasV2::SourceRevision.capture(
        AdamasV2::SourceUnitKey.new("block-parameter-foreign", "mem://block-parameter/foreign", "root"),
        source.to_slice
      )
      foreign_span = AdamasV2::SourceSpan.new(foreign_revision, nested.source_span.start_byte, nested.source_span.end_byte)
      foreign_nested = AdamasV2::BlockParameterMetadata.tuple(foreign_span, nested.children)
      outer_children = outer.children
      outer_children[outer_children.size - 1] = foreign_nested
      foreign_outer = AdamasV2::BlockParameterMetadata.tuple(outer.source_span, outer_children)
      block_parameter_ownership_nodes_with(tree, [foreign_outer]).tap do |nodes|
        AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
      end
    end
  end

  it "rejects turning a destructured binding reference into a same-span receiver-free Call" do
    source = "items.each do |(head, (nested, _))|\n  head\n  nested\nend\n"
    tree = block_parameter_ownership_tree(source, "binding-role")
    nested_start = source.byte_index("\n  nested\n").not_nil!.to_i64 + "\n  ".bytesize
    reference = tree.nodes.find do |node|
      node.kind.var? && node.name == "nested" && node.span.start_byte == nested_start
    end.not_nil!

    forged_nodes = tree.nodes
    forged_nodes[reference.ref.index.to_i32] = block_parameter_ownership_copy_node(
      reference,
      kind: AdamasV2::SyntaxNodeKind::Call,
      call_form: AdamasV2::CallForm::Implicit
    )
    block_parameter_ownership_rejects(tree, forged_nodes, "recursive formal leaves must classify matching reads as Var")
  end
end
