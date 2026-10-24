require "../spec_helper"

module AdamasV2
  # A narrow probe for the direct-self IsA owner grant. It deliberately uses
  # the already validated parser arena and does not publish forged trees.
  class TernaryShapeOwnerProbe
    def self.direct_self_valid?(tree : SyntaxTree, method_ref : NodeRef, nonfinal_body : Bool = false) : Bool
      nodes = tree.nodes
      parents = Array(Int32).new(nodes.size, -1)
      nodes.each_with_index do |node, parent|
        node.children.each { |child| parents[child.index.to_i32] = parent.to_i32 }
      end

      method_index = method_ref.index.to_i32
      if nonfinal_body
        body_index = parents[method_index]?
        return false unless body_index && body_index >= 0
        owner_index = parents[body_index]?
        return false unless owner_index && owner_index >= 0
        owner = nodes[owner_index]
        children = owner.children
        return false if children.empty?
        nodes[owner_index] = SyntaxNode.new(
          owner.ref, owner.kind, owner.span, owner.name, owner.value,
          children + [children.first], owner.call_form, owner.name_span,
          owner.path_is_absolute, owner.is_struct, owner.is_abstract,
          owner.visibility, owner.end_span, owner.integer_literal,
          owner.block_parameters, owner.header_span
        )
      end

      DirectSelfNominalMethodOwnerValidator.new(nodes, SyntaxSourceLayout.new(tree.revision))
        .valid?(method_index, parents)
    end
  end
end

private def ternary_shape_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("ternary-shape-#{label}", "mem://ternary-shape/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def ternary_shape_copy(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
  name : String? = node.name,
  value : String? = node.value,
  call_form : AdamasV2::CallForm? = node.call_form,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  absolute : Bool = node.path_is_absolute,
  is_struct : Bool = node.is_struct,
  is_abstract : Bool = node.is_abstract,
  visibility : AdamasV2::DeclarationVisibility? = node.visibility,
  end_span : AdamasV2::SourceSpan? = node.end_span,
  integer_literal : AdamasV2::IntegerLiteralPayload? = node.integer_literal,
  block_parameters : Array(AdamasV2::BlockParameterMetadata) = node.block_parameters,
  header_span : AdamasV2::SourceSpan? = node.header_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, node.kind, span, name, value, children, call_form, name_span,
    absolute, is_struct, is_abstract, visibility, end_span, integer_literal,
    block_parameters, header_span
  )
end

private def ternary_shape_publish(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map do |node|
    node.ref == replacement.ref ? replacement : node
  end
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def ternary_shape_rehome(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
end

private def ternary_shape_rebound_parts(
  tree : AdamasV2::SyntaxTree,
  source : String,
) : {AdamasV2::SourceRevision, AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode)}
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "ternary-shape-rebound")
  refs = tree.nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  nodes = tree.nodes.map do |node|
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name, ternary_shape_rehome(parameter.name_span, revision)
      )
    end
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32], node.kind,
      ternary_shape_rehome(node.span, revision), node.name, node.value,
      node.children.map { |child| refs[child.index.to_i32] }, node.call_form,
      node.name_span.try { |span| ternary_shape_rehome(span, revision) },
      node.path_is_absolute, node.is_struct, node.is_abstract, node.visibility,
      node.end_span.try { |span| ternary_shape_rehome(span, revision) },
      node.integer_literal, parameters,
      node.header_span.try { |span| ternary_shape_rehome(span, revision) }
    )
  end
  {revision, arena, refs[tree.root.index.to_i32], nodes}
end

private def ternary_shape_complete(source : String, label : String) : {AdamasV2::SyntaxTree, AdamasV2::SyntaxNode}
  result = ternary_shape_parse(source, label)
  issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
  tree = result.tree.not_nil!
  ternary = tree.nodes.find(&.kind.ternary?).not_nil!
  {tree, ternary}
end

describe "Ternary source and shape guards" do
  it "authenticates each delimiter byte against the same source revision" do
    source = "flag ? 1 : 2\n"
    tree, _ternary = ternary_shape_complete(source, "delimiter-origin")

    {source.sub("?", "!"), source.sub(":", ";")}.each do |changed_source|
      revision, arena, root, nodes = ternary_shape_rebound_parts(tree, changed_source)
      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
      end
    end
  end

  it "rejects clipped ternary and arm spans" do
    tree, ternary = ternary_shape_complete("flag ? 1 : 2\n", "clipped-spans")
    true_arm = tree.resolve(ternary.children[1])
    false_arm = tree.resolve(ternary.children[2])

    clipped_root = AdamasV2::SourceSpan.new(
      tree.revision, ternary.span.start_byte + 1, ternary.span.end_byte
    )
    expect_raises(ArgumentError) do
      ternary_shape_publish(tree, ternary_shape_copy(ternary, span: clipped_root))
    end

    clipped_true = AdamasV2::SourceSpan.new(
      tree.revision, true_arm.span.start_byte + 1, true_arm.span.end_byte
    )
    expect_raises(ArgumentError) do
      ternary_shape_publish(tree, ternary_shape_copy(tree.resolve(ternary.children[1]), span: clipped_true))
    end

    clipped_false = AdamasV2::SourceSpan.new(
      tree.revision, false_arm.span.start_byte, false_arm.span.end_byte - 1
    )
    expect_raises(ArgumentError) do
      ternary_shape_publish(tree, ternary_shape_copy(tree.resolve(ternary.children[2]), span: clipped_false))
    end
  end

  it "rejects reordered, missing, duplicate, or extra child edges and injected payload" do
    tree, ternary = ternary_shape_complete("flag ? 1 : 2\n", "edge-shape")
    children = ternary.children

    [
      ternary_shape_copy(ternary, children: children.reverse),
      ternary_shape_copy(ternary, children: children[0...2]),
      ternary_shape_copy(ternary, children: [children[0], children[1], children[1]]),
      ternary_shape_copy(ternary, children: children + [children[0]]),
      ternary_shape_copy(ternary, name: "conditional"),
      ternary_shape_copy(ternary, value: "true"),
      ternary_shape_copy(ternary, call_form: AdamasV2::CallForm::Operator),
    ].each do |forged|
      expect_raises(ArgumentError) { ternary_shape_publish(tree, forged) }
    end
  end

  it "rejects child references and spans owned by another arena or revision" do
    tree, ternary = ternary_shape_complete("flag ? 1 : 2\n", "foreign-origin")
    foreign_arena = AdamasV2::ArenaId.create(tree.revision, "ternary-shape-foreign")
    foreign_ref = AdamasV2::NodeRef.new(foreign_arena, 0_i64)
    foreign_children = ternary.children
    foreign_children[0] = foreign_ref
    expect_raises(ArgumentError) do
      ternary_shape_publish(tree, ternary_shape_copy(ternary, children: foreign_children))
    end

    foreign_revision = AdamasV2::SourceRevision.capture(tree.revision.unit, tree.revision.bytes)
    foreign_span = AdamasV2::SourceSpan.new(
      foreign_revision, ternary.span.start_byte, ternary.span.end_byte
    )
    expect_raises(ArgumentError) do
      ternary_shape_publish(tree, ternary_shape_copy(ternary, span: foreign_span))
    end
  end

  it "admits common expression owners while preserving the direct-self owner facts" do
    fixture_dir = File.expand_path("fixtures/parser_source_span_full_file", __DIR__)
    production_source = File.read(File.join(fixture_dir, "ternary_nominal_inventory_production.cr"))
    production_result = ternary_shape_parse(production_source, "self-owner-measured")
    production_result.status.should eq(AdamasV2::ParseStatus::Complete), production_result.issue.try(&.message)
    production_tree = production_result.tree.not_nil!
    production_method = production_tree.nodes.find do |node|
      node.kind.method_def? && node.name == "collect"
    end.not_nil!
    receiver_ref = production_method.children.first?
    receiver_ref.should_not be_nil
    production_tree.resolve(receiver_ref.not_nil!).kind.method_self_receiver?.should be_true
    AdamasV2::TernaryShapeOwnerProbe.direct_self_valid?(production_tree, production_method.ref).should be_true
    AdamasV2::TernaryShapeOwnerProbe.direct_self_valid?(production_tree, production_method.ref, true).should be_false

    wrapper_source = production_source.sub("    def self.collect", "    private def self.collect")
    wrapper_with_predicate = ternary_shape_parse(wrapper_source, "self-owner-wrapper-predicate")
    wrapper_with_predicate.status.should eq(AdamasV2::ParseStatus::Complete), wrapper_with_predicate.issue.try(&.message)
    wrapper_tree = wrapper_with_predicate.tree.not_nil!
    wrapper_tree.nodes.count(&.kind.is_a_predicate?).should eq(1)
    wrapper_ternary = wrapper_tree.nodes.find(&.kind.ternary?).not_nil!
    wrapper_tree.resolve(wrapper_ternary.children.first).kind.is_a_predicate?.should be_true
    wrapper_method = wrapper_tree.nodes.find do |node|
      node.kind.method_def? && node.name == "collect"
    end.not_nil!
    AdamasV2::TernaryShapeOwnerProbe.direct_self_valid?(wrapper_tree, wrapper_method.ref).should be_false

    wrapper_without_predicate = ternary_shape_parse(
      wrapper_source.sub("outcome.is_a?(NominalInventoryCollected) ? outcome.inventory : nil", "nil"),
      "self-owner-wrapper-control"
    )
    wrapper_without_predicate.status.should eq(AdamasV2::ParseStatus::Complete), wrapper_without_predicate.issue.try(&.message)
    wrapper_tree = wrapper_without_predicate.tree.not_nil!
    wrapper_method = wrapper_tree.nodes.find do |node|
      node.kind.method_def? && node.name == "collect"
    end.not_nil!
    AdamasV2::TernaryShapeOwnerProbe.direct_self_valid?(wrapper_tree, wrapper_method.ref).should be_false

    other_receiver_source = production_source.sub("def self.collect", "def outcome.collect")
    other_receiver = ternary_shape_parse(other_receiver_source, "self-owner-other-receiver")
    (other_receiver.status.unsupported? || other_receiver.status.rejected?).should be_true
    other_receiver.tree.should be_nil
  end
end
