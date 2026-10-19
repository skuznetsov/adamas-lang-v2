require "../spec_helper"

private def nonempty_array_ownership_parse(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nonempty-array-ownership", "mem://nonempty-array-ownership/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def nonempty_array_ownership_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def nonempty_array_ownership_rehome_span(
  span : AdamasV2::SourceSpan?,
  revision : AdamasV2::SourceRevision,
) : AdamasV2::SourceSpan?
  span.try { |old| AdamasV2::SourceSpan.new(revision, old.start_byte, old.end_byte) }
end

private def nonempty_array_ownership_append_postorder(
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  visited : Array(Int64),
  ordered : Array(AdamasV2::SyntaxNode),
) : Nil
  return if visited.includes?(ref.index)

  visited << ref.index
  node = tree.resolve(ref)
  node.children.reverse.each do |child_ref|
    nonempty_array_ownership_append_postorder(tree, child_ref, visited, ordered)
  end
  ordered << node
end

private def nonempty_array_ownership_clone(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
  mutation : Symbol = :none,
  reverse_allocation : Bool = false,
  array_spelling : String = "[1, 2]",
) : AdamasV2::SyntaxTree
  source.bytesize.should eq(tree.revision.bytes.size)
  target = tree.nodes.find do |node|
    nonempty_array_ownership_text(tree.revision, node.span) == array_spelling
  end.not_nil!

  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "nonempty-array-ownership-#{label}")
  ordered_nodes = if reverse_allocation
                    reordered = [] of AdamasV2::SyntaxNode
                    nonempty_array_ownership_append_postorder(tree, tree.root, [] of Int64, reordered)
                    reordered
                  else
                    tree.nodes
                  end
  refs = {} of Int64 => AdamasV2::NodeRef
  ordered_nodes.each_with_index do |node, index|
    refs[node.ref.index] = AdamasV2::NodeRef.new(arena, index.to_i64)
  end

  nodes = ordered_nodes.map do |node|
    children = node.children.map { |child| refs[child.index] }
    if node.ref == target.ref
      case mutation
      when :reverse_children
        children = children.reverse
      when :duplicate_first
        children = [children.first, children.first]
      when :missing_last
        children.pop
      end
    end

    node_span = AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
    if node.ref == target.ref && mutation == :clipped_span
      node_span = AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte - 1)
    end

    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        AdamasV2::SourceSpan.new(revision, parameter.name_span.start_byte, parameter.name_span.end_byte)
      )
    end

    AdamasV2::SyntaxNode.new(
      refs[node.ref.index],
      node.kind,
      node_span,
      node.name,
      node.value,
      children,
      node.call_form,
      nonempty_array_ownership_rehome_span(node.name_span, revision),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      nonempty_array_ownership_rehome_span(node.end_span, revision),
      node.integer_literal,
      parameters,
      nonempty_array_ownership_rehome_span(node.header_span, revision)
    )
  end

  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index], nodes)
end

private def nonempty_array_ownership_quote_decoy(source : String, spelling : String) : String
  start = source.index(spelling).not_nil!
  finish = start + spelling.bytesize
  bytes = source.to_slice.dup
  bytes[start - 1] = '"'.ord.to_u8
  bytes[finish] = '"'.ord.to_u8
  String.new(bytes)
end

describe "nonempty array literal publication ownership" do
  it "accepts unchanged rebasing and reverse node allocation with ordered nested arrays" do
    source = "class NonemptyArrayReverseAllocationProbe\n  def values\n    [[1, 2], [3, 4]]\n  end\nend\n"
    _revision, result = nonempty_array_ownership_parse(source, "reverse-allocation")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    control = nonempty_array_ownership_clone(tree, source, "unchanged-control")
    outer = control.nodes.find do |node|
      nonempty_array_ownership_text(control.revision, node.span) == "[[1, 2], [3, 4]]"
    end.not_nil!
    outer.children.size.should eq(2)
    first = control.resolve(outer.children[0])
    second = control.resolve(outer.children[1])
    nonempty_array_ownership_text(control.revision, first.span).should eq("[1, 2]")
    nonempty_array_ownership_text(control.revision, second.span).should eq("[3, 4]")

    reverse_allocated = nonempty_array_ownership_clone(
      tree,
      source,
      "reverse-allocation-control",
      reverse_allocation: true,
      array_spelling: "[1, 2]"
    )
    reversed_outer = reverse_allocated.nodes.find do |node|
      nonempty_array_ownership_text(reverse_allocated.revision, node.span) == "[[1, 2], [3, 4]]"
    end.not_nil!
    reversed_outer.children.size.should eq(2)
    nonempty_array_ownership_text(reverse_allocated.revision, reverse_allocated.resolve(reversed_outer.children[0]).span).should eq("[1, 2]")
    nonempty_array_ownership_text(reverse_allocated.revision, reverse_allocated.resolve(reversed_outer.children[1]).span).should eq("[3, 4]")
  end

  it "rejects reordered, duplicated, missing, or clipped element structure" do
    source = "class NonemptyArrayForgeryProbe\n  def values\n    [1, 2]\n  end\nend\n"
    _revision, result = nonempty_array_ownership_parse(source, "element-forgeries")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    {
      {:reverse_children, "reordered-elements"},
      {:duplicate_first, "duplicated-element-reference"},
      {:missing_last, "missing-element"},
      {:clipped_span, "clipped-array-span"},
    }.each do |mutation, label|
      expect_raises(ArgumentError) do
        nonempty_array_ownership_clone(tree, source, label, mutation, array_spelling: "[1, 2]")
      end
    end
  end

  it "rejects comma and delimiter bytes borrowed from changed same-length source" do
    source = "class NonemptyArraySourceForgeryProbe\n  def values\n    [1, 2]\n  end\nend\n"
    _revision, result = nonempty_array_ownership_parse(source, "source-forgeries")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    unchanged = nonempty_array_ownership_clone(tree, source, "same-source-control")
    unchanged.nodes.find { |node| nonempty_array_ownership_text(unchanged.revision, node.span) == "[1, 2]" }.should_not be_nil

    original_array = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral &&
        nonempty_array_ownership_text(tree.revision, node.span) == "[1, 2]"
    end.not_nil!
    original_array.children.size.should eq(2)
    original_element_spans = original_array.children.map do |child_ref|
      child = tree.resolve(child_ref)
      child.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      child.span
    end

    {
      {"pipe-instead-of-comma", "[1| 2]"},
      {"fat-arrow-instead-of-comma", "[1=>2]"},
    }.each do |label, replacement|
      changed_source = source.sub("[1, 2]", replacement)
      changed_source.bytesize.should eq(source.bytesize)
      changed_revision = AdamasV2::SourceRevision.capture(tree.revision.unit, changed_source.to_slice)
      original_element_spans.each_with_index do |span, index|
        changed_span = AdamasV2::SourceSpan.new(changed_revision, span.start_byte, span.end_byte)
        nonempty_array_ownership_text(changed_revision, changed_span).should eq(["1", "2"][index])
      end

      expect_raises(ArgumentError) do
        nonempty_array_ownership_clone(tree, changed_source, label, array_spelling: "[1, 2]")
      end
    end

    comma_source = source.sub("[1, 2]", "[1  2]")
    comma_source.bytesize.should eq(source.bytesize)
    expect_raises(ArgumentError) do
      nonempty_array_ownership_clone(tree, comma_source, "missing-comma", array_spelling: "[1, 2]")
    end

    comment_source = source.sub("[1, 2]", "#1, 2]")
    comment_source.bytesize.should eq(source.bytesize)
    expect_raises(ArgumentError) do
      nonempty_array_ownership_clone(tree, comment_source, "comment-delimiter-decoy", array_spelling: "[1, 2]")
    end

    mismatched_close_source = source.sub("[1, 2]", "[1, 2)")
    mismatched_close_source.bytesize.should eq(source.bytesize)
    expect_raises(ArgumentError) do
      nonempty_array_ownership_clone(tree, mismatched_close_source, "mismatched-delimiter-pair", array_spelling: "[1, 2]")
    end

    string_source = nonempty_array_ownership_quote_decoy(source, "[1, 2]")
    string_source.bytesize.should eq(source.bytesize)
    expect_raises(ArgumentError) do
      nonempty_array_ownership_clone(tree, string_source, "string-delimiter-decoy", array_spelling: "[1, 2]")
    end
  end
end
