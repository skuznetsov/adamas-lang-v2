require "../spec_helper"

private def empty_typed_array_shape_parse(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("empty-typed-array-shape", "mem://empty-typed-array-shape/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def empty_typed_array_shape_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def empty_typed_array_shape_rehome_span(
  span : AdamasV2::SourceSpan,
  revision : AdamasV2::SourceRevision,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
end

private def empty_typed_array_shape_clone_revision(
  tree : AdamasV2::SyntaxTree,
  label : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, tree.revision.bytes)
  arena = AdamasV2::ArenaId.create(revision, "empty-array-shape-#{label}")
  refs = tree.nodes.map { |node| AdamasV2::NodeRef.new(arena, node.ref.index) }
  nodes = tree.nodes.map do |node|
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(
        parameter.name,
        empty_typed_array_shape_rehome_span(parameter.name_span, revision)
      )
    end
    AdamasV2::SyntaxNode.new(
      refs[node.ref.index.to_i32],
      node.kind,
      empty_typed_array_shape_rehome_span(node.span, revision),
      node.name,
      node.value,
      node.children.map { |child| refs[child.index.to_i32] },
      node.call_form,
      node.name_span.try { |span| empty_typed_array_shape_rehome_span(span, revision) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| empty_typed_array_shape_rehome_span(span, revision) },
      node.integer_literal,
      parameters,
      node.header_span.try { |span| empty_typed_array_shape_rehome_span(span, revision) }
    )
  end
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def empty_typed_array_shape_publish_fragment(
  source : String,
  label : String,
  array_span : Tuple(Int64, Int64),
  path_span : Tuple(Int64, Int64),
  segment_span : Tuple(Int64, Int64),
  segment_name : String,
  array_child_count : Int32 = 1,
  path_child_kind : AdamasV2::SyntaxNodeKind = AdamasV2::SyntaxNodeKind::Path,
  array_name : String? = nil,
  foreign_array_span : Bool = false,
  foreign_path_span : Bool = false,
  foreign_array_child : Bool = false,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("empty-typed-array-shape", "mem://empty-typed-array-shape/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "empty-array-fragment-#{label}")
  nodes = [] of AdamasV2::SyntaxNode
  type_revision = if foreign_path_span
                    AdamasV2::SourceRevision.capture(revision.unit, revision.bytes)
                  else
                    revision
                  end
  type_ref : AdamasV2::NodeRef
  extra_child_ref : AdamasV2::NodeRef
  array_ref : AdamasV2::NodeRef
  if path_child_kind.path?
    segment_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    type_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    extra_child_ref = AdamasV2::NodeRef.new(arena, 2_i64)
    array_ref = AdamasV2::NodeRef.new(arena, array_child_count > 1 ? 3_i64 : 2_i64)
    segment = AdamasV2::SyntaxNode.new(
      segment_ref,
      AdamasV2::SyntaxNodeKind::PathSegment,
      AdamasV2::SourceSpan.new(revision, segment_span[0], segment_span[1]),
      segment_name,
      nil,
      [] of AdamasV2::NodeRef
    )
    nodes << segment
    nodes << AdamasV2::SyntaxNode.new(
      type_ref,
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SourceSpan.new(type_revision, path_span[0], path_span[1]),
      nil,
      nil,
      [segment_ref]
    )
  else
    type_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    extra_child_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    array_ref = AdamasV2::NodeRef.new(arena, array_child_count > 1 ? 2_i64 : 1_i64)
    nodes << AdamasV2::SyntaxNode.new(
      type_ref,
      path_child_kind,
      AdamasV2::SourceSpan.new(type_revision, path_span[0], path_span[1]),
      nil,
      segment_name,
      [] of AdamasV2::NodeRef
    )
  end
  if array_child_count > 1
    nodes << AdamasV2::SyntaxNode.new(
      extra_child_ref,
      AdamasV2::SyntaxNodeKind::TypeName,
      AdamasV2::SourceSpan.new(revision, path_span[0], path_span[1]),
      nil,
      segment_name,
      [] of AdamasV2::NodeRef
    )
  end
  child_ref = if foreign_array_child
                other_arena = AdamasV2::ArenaId.create(revision, "foreign-array-fragment-#{label}")
                AdamasV2::NodeRef.new(other_arena, type_ref.index)
              else
                type_ref
              end
  children = [] of AdamasV2::NodeRef
  if array_child_count > 0
    children << child_ref
  end
  if array_child_count > 1
    children << extra_child_ref
  end
  array_revision = if foreign_array_span
                     AdamasV2::SourceRevision.capture(revision.unit, revision.bytes)
                   else
                     revision
                   end
  array = AdamasV2::SyntaxNode.new(
    array_ref,
    AdamasV2::SyntaxNodeKind::ArrayLiteral,
    AdamasV2::SourceSpan.new(array_revision, array_span[0], array_span[1]),
    array_name,
    nil,
    children
  )
  nodes << array
  AdamasV2::SyntaxTree.new(revision, arena, array_ref, nodes)
end

private def empty_typed_array_shape_publish_bare(
  source : String,
  label : String,
  language_profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
  span_end : Int64? = nil,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("empty-typed-array-shape", "mem://empty-typed-array-shape/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "bare-array-fragment-#{label}")
  ref = AdamasV2::NodeRef.new(arena, 0_i64)
  node = AdamasV2::SyntaxNode.new(
    ref,
    AdamasV2::SyntaxNodeKind::ArrayLiteral,
    AdamasV2::SourceSpan.new(revision, 0_i64, span_end || source.bytesize.to_i64),
    nil,
    nil,
    [] of AdamasV2::NodeRef
  )
  AdamasV2::SyntaxTree.new(revision, arena, ref, [node], language_profile: language_profile)
end

describe "empty typed ArrayLiteral source shape" do
  it "publishes only an exact ExperimentalAdamas bare-empty ArrayLiteral" do
    accepted = empty_typed_array_shape_publish_bare("[]", "bare-control")
    accepted.resolve(accepted.root).kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    accepted.resolve(accepted.root).children.should be_empty

    expect_raises(ArgumentError) do
      empty_typed_array_shape_publish_bare(
        "[]",
        "crystal-profile",
        AdamasV2::SourceLanguageProfile::Crystal
      )
    end
    expect_raises(ArgumentError) do
      empty_typed_array_shape_publish_bare("[ ]", "spaced-brackets")
    end
    expect_raises(ArgumentError) do
      empty_typed_array_shape_publish_bare("[] of Item", "unconsumed-typed-suffix", span_end: 2_i64)
    end
  end

  it "uses the complete authored marker and one full Path child" do
    forms = [
      {"[] of Item", "Item"},
      {"[]of Item", "Item"},
      {"[]  of  Item", "Item"},
      {"[]\tof\tItemSuffix", "ItemSuffix"},
    ]
    source = "class ShapeProbe\n"
    forms.each_with_index do |form_and_type, index|
      form = form_and_type[0]
      source += "  def value#{index}\n    #{form}\n  end\n"
    end
    source += "end\n"

    revision, result = empty_typed_array_shape_parse(source, "path-and-span")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    tree = result.tree.not_nil!
    arrays = tree.nodes.select { |node| node.kind.to_s == "ArrayLiteral" }
    arrays.size.should eq(forms.size)
    arrays.each_with_index do |array, index|
      array.span.validate_for!(revision)
      empty_typed_array_shape_text(revision, array.span).should eq(forms[index][0])
      array.children.size.should eq(1)
      type_path = tree.resolve(array.children.first)
      type_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      type_path.children.size.should eq(1)
      segment = tree.resolve(type_path.children.first)
      segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
      segment.name.not_nil!.should eq(forms[index][1])
      empty_typed_array_shape_text(revision, type_path.span).should eq(forms[index][1])
    end
  end

  it "does not manufacture ArrayLiteral nodes from comment or string bytes" do
    source = <<-CRYSTAL
      class ShapeProbe
        # [] of CommentOnly
        def value : String
          "[] of StringOnly"
        end
      end
      CRYSTAL
    _revision, result = empty_typed_array_shape_parse(source, "comment-string-borrow")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    result.tree.not_nil!.nodes.count { |node| node.kind.to_s == "ArrayLiteral" }.should eq(0)
  end

  it "keeps a complete suffix identifier instead of accepting its prefix" do
    source = "class ShapeProbe\n  def value\n    [] of ItemSuffix\n  end\nend\n"
    revision, result = empty_typed_array_shape_parse(source, "whole-identifier")
    issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
    result.status.should eq(AdamasV2::ParseStatus::Complete), "status=#{result.status}, issue=#{issue}"
    tree = result.tree.not_nil!
    array = tree.nodes.find { |node| node.kind.to_s == "ArrayLiteral" }.not_nil!
    array.children.size.should eq(1)
    path = tree.resolve(array.children.first)
    path.children.size.should eq(1)
    segment = tree.resolve(path.children.first)
    segment.name.not_nil!.should eq("ItemSuffix")
    empty_typed_array_shape_text(revision, array.span).should eq("[] of ItemSuffix")
    empty_typed_array_shape_text(revision, path.span).should eq("ItemSuffix")
  end

  it "rejects grammar outside the horizontal empty-array type corridor" do
    sources = {
      {"[]\nof Item", "newline-before-of"},
      {"[] of\nItem", "newline-before-type"},
      {"[] # comment\nof Item", "comment-corridor"},
      {"[ ] of Item", "nonadjacent-brackets"},
    }
    sources.each do |expression, label|
      source = "class ShapeProbe\n  def value\n    #{expression}\n  end\nend\n"
      _revision, result = empty_typed_array_shape_parse(source, label)
      result.status.complete?.should be_false, "#{label}: unexpectedly complete"
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "uses the common recursive type grammar for qualified and generic array elements" do
    qualified_source = "class ShapeProbe\n  def value\n    [] of ShapeProbe::Item\n  end\nend\n"
    qualified_revision, qualified_result = empty_typed_array_shape_parse(qualified_source, "qualified-path")
    qualified_result.status.should eq(AdamasV2::ParseStatus::Complete), qualified_result.issue.try(&.message)
    qualified_tree = qualified_result.tree.not_nil!
    qualified_array = qualified_tree.nodes.find { |node| node.kind.to_s == "ArrayLiteral" }.not_nil!
    empty_typed_array_shape_text(qualified_revision, qualified_array.span).should eq("[] of ShapeProbe::Item")
    qualified_array.children.size.should eq(1)
    qualified_path = qualified_tree.resolve(qualified_array.children.first)
    qualified_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    empty_typed_array_shape_text(qualified_revision, qualified_path.span).should eq("ShapeProbe::Item")
    qualified_path.children.map { |ref| qualified_tree.resolve(ref).name }.should eq(["ShapeProbe", "Item"] of String?)

    generic_source = "class ShapeProbe\n  def value\n    [] of Array(Item)\n  end\nend\n"
    generic_revision, generic_result = empty_typed_array_shape_parse(generic_source, "generic-path")
    generic_result.status.should eq(AdamasV2::ParseStatus::Complete), generic_result.issue.try(&.message)
    generic_tree = generic_result.tree.not_nil!
    generic_array = generic_tree.nodes.find { |node| node.kind.to_s == "ArrayLiteral" }.not_nil!
    empty_typed_array_shape_text(generic_revision, generic_array.span).should eq("[] of Array(Item)")
    generic_array.children.size.should eq(1)
    generic_type = generic_tree.resolve(generic_array.children.first)
    generic_type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    empty_typed_array_shape_text(generic_revision, generic_type.span).should eq("Array(Item)")
    generic_type.children.size.should eq(2)
    generic_type.children.map { |ref| generic_tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::Path,
    ])
    generic_type.children.map { |ref| empty_typed_array_shape_text(generic_revision, generic_tree.resolve(ref).span) }
      .should eq(["Array", "Item"])
  end

  it "publishes a full tree cloned onto a fresh source revision" do
    source = "class ShapeProbe\n  def value\n    1\n    [] of Item\n    2\n  end\nend\n"
    _revision, result = empty_typed_array_shape_parse(source, "valid-clone")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    original = result.tree.not_nil!

    cloned = empty_typed_array_shape_clone_revision(original, "valid-clone")
    cloned.revision.id.should_not eq(original.revision.id)
    cloned.arena_id.should_not eq(original.arena_id)
    cloned.nodes.size.should eq(original.nodes.size)
    cloned.nodes.count(&.kind.array_literal?).should eq(1)
  end

  it "rejects forged ArrayLiteral nodes through SyntaxTree publication" do
    valid = "[] of Item"
    valid_array = {0_i64, 10_i64}
    valid_path = {6_i64, 10_i64}

    accepted = empty_typed_array_shape_publish_fragment(
      valid, "minimal-fragment-control", valid_array, valid_path, valid_path, "Item"
    )
    accepted.resolve(accepted.root).kind.should eq(AdamasV2::SyntaxNodeKind::ArrayLiteral)
    accepted.resolve(accepted.root).children.size.should eq(1)

    expect_raises(ArgumentError) do
      empty_typed_array_shape_publish_fragment(
        valid, "foreign-span", valid_array, valid_path, valid_path, "Item",
        foreign_array_span: true
      )
    end
    expect_raises(ArgumentError) do
      empty_typed_array_shape_publish_fragment(
        valid, "foreign-ref", valid_array, valid_path, valid_path, "Item",
        foreign_array_child: true
      )
    end
    expect_raises(ArgumentError) do
      empty_typed_array_shape_publish_fragment(
        valid, "foreign-path-span", valid_array, valid_path, valid_path, "Item",
        foreign_path_span: true
      )
    end
    expect_raises(ArgumentError) do
      empty_typed_array_shape_publish_fragment(
        valid, "wrong-arity", valid_array, valid_path, valid_path, "Item",
        array_child_count: 0
      )
    end
    expect_raises(ArgumentError) do
      empty_typed_array_shape_publish_fragment(
        valid, "extra-child", valid_array, valid_path, valid_path, "Item",
        array_child_count: 2
      )
    end
    expect_raises(ArgumentError) do
      empty_typed_array_shape_publish_fragment(
        valid, "wrong-child-kind", valid_array, valid_path, valid_path, "Item",
        path_child_kind: AdamasV2::SyntaxNodeKind::TypeName
      )
    end
    expect_raises(ArgumentError) do
      empty_typed_array_shape_publish_fragment(
        valid, "forbidden-metadata", valid_array, valid_path, valid_path, "Item",
        array_name: "forged"
      )
    end
  end

  it "rejects widened and prefix-truncated source spans at publication" do
    source = "[] of ItemSuffix"
    # The source really contains ItemSuffix. A fragment ending after Item
    # cannot authenticate that prefix as a complete type Path.
    expect_raises(ArgumentError) do
      empty_typed_array_shape_publish_fragment(
        source, "truncated-identifier", {0_i64, 10_i64}, {6_i64, 10_i64}, {6_i64, 10_i64}, "Item"
      )
    end
    # Widening the parent past the exact authored literal must also fail even
    # though the Path child remains a valid source-backed identifier.
    expect_raises(ArgumentError) do
      empty_typed_array_shape_publish_fragment(
        "x[] of Item", "widened-array-span", {0_i64, 11_i64}, {7_i64, 11_i64}, {7_i64, 11_i64}, "Item"
      )
    end
  end

  it "does not borrow bracket bytes from comments, strings, escapes, or macros" do
    cases = [
      {"# [] of Item\n", 2_i64},
      {"\"[] of Item\"", 1_i64},
      {"\\[] of Item", 1_i64},
      {"{{ [] of Item }}", 3_i64},
    ]
    cases.each_with_index do |(source, start), index|
      finish = start + 10
      expect_raises(ArgumentError) do
        empty_typed_array_shape_publish_fragment(
          source,
          "borrowed-source-#{index}",
          {start, finish},
          {start + 6, finish},
          {start + 6, finish},
          "Item"
        )
      end
    end
  end
end
