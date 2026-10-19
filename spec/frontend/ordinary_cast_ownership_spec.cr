require "../spec_helper"

private def postfix_cast_kind : AdamasV2::SyntaxNodeKind
  AdamasV2::SyntaxNodeKind.parse("Cast")
end

private def postfix_cast_parse(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("postfix-cast-adversary", "mem://postfix-cast/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def postfix_cast_method_source(body : String) : String
  "class CastProbe\n  def value(value : Int32)\n    #{body}\n  end\nend\n"
end

private def postfix_cast_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def postfix_cast_rebase_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
end

private def postfix_cast_rebase_node(
  node : AdamasV2::SyntaxNode,
  ref : AdamasV2::NodeRef,
  children : Array(AdamasV2::NodeRef),
  revision : AdamasV2::SourceRevision,
) : AdamasV2::SyntaxNode
  parameters = node.block_parameters.map do |parameter|
    AdamasV2::BlockParameterMetadata.new(parameter.name, postfix_cast_rebase_span(parameter.name_span, revision))
  end
  AdamasV2::SyntaxNode.new(
    ref,
    node.kind,
    postfix_cast_rebase_span(node.span, revision),
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span.try { |span| postfix_cast_rebase_span(span, revision) },
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span.try { |span| postfix_cast_rebase_span(span, revision) },
    node.integer_literal,
    parameters,
    node.header_span.try { |span| postfix_cast_rebase_span(span, revision) }
  )
end

private def postfix_cast_rebase_tree(tree : AdamasV2::SyntaxTree, label : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, tree.revision.bytes)
  arena = AdamasV2::ArenaId.create(revision, "postfix-cast-rebase-#{label}")
  refs = tree.nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  nodes = tree.nodes.map do |node|
    children = node.children.map { |child| refs[child.index.to_i32] }
    postfix_cast_rebase_node(node, refs[node.ref.index.to_i32], children, revision)
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def postfix_cast_clone(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
  span : AdamasV2::SourceSpan,
  children : Array(AdamasV2::NodeRef),
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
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

private def postfix_cast_replace(tree : AdamasV2::SyntaxTree, replacement : AdamasV2::SyntaxNode) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| node.ref == replacement.ref ? replacement : node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def postfix_cast_require_complete(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::SyntaxTree, AdamasV2::SyntaxNode}
  revision, result = postfix_cast_parse(source, label)
  issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
  result.issue.should be_nil
  tree = result.tree.not_nil!
  cast = tree.nodes.find { |node| node.kind.to_s == "Cast" }.not_nil!
  {revision, tree, cast}
end

describe "ordinary postfix Cast public-tree adversary" do
  it "publishes .as(Type) and remains valid after unchanged source/arena rebasing" do
    source = postfix_cast_method_source("value.as(Int32)")
    revision, tree, cast = postfix_cast_require_complete(source, "ordinary-cast-rebase")
    cast.children.size.should eq(2)
    cast.name.should be_nil
    cast.value.should be_nil
    cast.call_form.should be_nil
    cast.name_span.should be_nil
    cast.end_span.should be_nil
    receiver = tree.resolve(cast.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target = tree.resolve(cast.children.last)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    postfix_cast_text(revision, cast.span).should eq("value.as(Int32)")

    rebased = postfix_cast_rebase_tree(tree, "valid-cast")
    rebased_cast = rebased.nodes.find { |node| node.kind.to_s == "Cast" }.not_nil!
    postfix_cast_text(rebased.revision, rebased_cast.span).should eq("value.as(Int32)")
    rebased.resolve(rebased_cast.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    rebased.resolve(rebased_cast.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "binds each cast kind to its own source keyword spelling" do
    ordinary_source = postfix_cast_method_source("value.as(Int32)")
    _revision, ordinary_tree, ordinary = postfix_cast_require_complete(ordinary_source, "cast-to-nilable-forgery")
    substituted_nilable = postfix_cast_clone(
      ordinary,
      AdamasV2::SyntaxNodeKind::NilableCast,
      ordinary.span,
      ordinary.children
    )
    expect_raises(ArgumentError) { postfix_cast_replace(ordinary_tree, substituted_nilable) }

    nilable_source = postfix_cast_method_source("value.as?(Int32)")
    _nilable_revision, nilable_tree, nilable = begin
      revision, result = postfix_cast_parse(nilable_source, "nilable-to-cast-forgery")
      issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
      result.status.should eq(AdamasV2::ParseStatus::Complete), issue
      tree = result.tree.not_nil!
      node = tree.nodes.find { |candidate| candidate.kind.to_s == "NilableCast" }.not_nil!
      {revision, tree, node}
    end
    substituted_cast = postfix_cast_clone(nilable, postfix_cast_kind, nilable.span, nilable.children)
    expect_raises(ArgumentError) { postfix_cast_replace(nilable_tree, substituted_cast) }
  end

  it "rejects a clipped closing parenthesis and borrowing one from an enclosing call" do
    source = postfix_cast_method_source("value.as(Int32)")
    _revision, tree, cast = postfix_cast_require_complete(source, "clipped-cast-close")
    clipped_span = AdamasV2::SourceSpan.new(tree.revision, cast.span.start_byte, cast.span.end_byte - 1)
    clipped = postfix_cast_clone(cast, cast.kind, clipped_span, cast.children)
    expect_raises(ArgumentError) { postfix_cast_replace(tree, clipped) }

    borrowed_source = postfix_cast_method_source("consume(value.as(Int32))")
    _borrowed_revision, borrowed_tree, borrowed_cast = postfix_cast_require_complete(borrowed_source, "borrowed-cast-close")
    borrowed_span = AdamasV2::SourceSpan.new(
      borrowed_tree.revision,
      borrowed_cast.span.start_byte,
      borrowed_cast.span.end_byte + 1
    )
    postfix_cast_text(borrowed_tree.revision, borrowed_span).should eq("value.as(Int32))")
    borrowed = postfix_cast_clone(borrowed_cast, borrowed_cast.kind, borrowed_span, borrowed_cast.children)
    expect_raises(ArgumentError) { postfix_cast_replace(borrowed_tree, borrowed) }
  end

  it "rejects reordered edges that move a recursive type into the receiver slot" do
    source = postfix_cast_method_source("value.as(Array(Int32?))")
    _revision, tree, cast = postfix_cast_require_complete(source, "recursive-type-receiver-forgery")
    receiver = tree.resolve(cast.children.first)
    target = tree.resolve(cast.children.last)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    reordered = postfix_cast_clone(cast, cast.kind, cast.span, [cast.children.last, cast.children.first])
    expect_raises(ArgumentError) { postfix_cast_replace(tree, reordered) }
  end
end
