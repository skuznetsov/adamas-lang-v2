require "../spec_helper"

private class StoredFieldUnionGuardBuilder
  getter source : String
  getter revision : AdamasV2::SourceRevision
  getter arena : AdamasV2::ArenaId

  @nodes : Array(AdamasV2::SyntaxNode)

  def initialize(@source : String, label : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("stored-field-union-forgery", "mem://stored-field-union-guard/#{label}", "root"),
      @source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, "stored-field-union-guard")
    @nodes = [] of AdamasV2::SyntaxNode
  end

  def span(start_byte : Int64, end_byte : Int64) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, start_byte, end_byte)
  end

  def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    name : String? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref, kind, node_span, name, nil, children, nil, nil, false, false, false, nil, end_span
    )
    ref
  end

  def finish(root : AdamasV2::NodeRef) : AdamasV2::SyntaxTree
    AdamasV2::SyntaxTree.new(@revision, @arena, root, @nodes)
  end

  def path(spelling : String, start_byte : Int64) : AdamasV2::NodeRef
    node_span = span(start_byte, start_byte + spelling.bytesize.to_i64)
    segment = append(AdamasV2::SyntaxNodeKind::PathSegment, node_span, name: spelling)
    append(AdamasV2::SyntaxNodeKind::Path, node_span, [segment])
  end
end

private def stored_field_union_guard_tree(
  source : String,
  label : String,
  target_name : String = "@value",
  reverse_arms : Bool = false,
) : {StoredFieldUnionGuardBuilder, AdamasV2::NodeRef}
  builder = StoredFieldUnionGuardBuilder.new(source, label)
  class_start = source.index("class").not_nil!.to_i64
  class_name_start = source.index("Cell").not_nil!.to_i64
  target_start = source.index("@value").not_nil!.to_i64
  first_start = source.index("Int32", target_start).not_nil!.to_i64
  second_start = source.index("String", first_start).not_nil!.to_i64
  second_end = second_start + "String".bytesize.to_i64
  class_end_start = source.rindex("end").not_nil!.to_i64

  target = builder.append(
    AdamasV2::SyntaxNodeKind::InstanceVariable,
    builder.span(target_start, target_start + "@value".bytesize.to_i64),
    name: target_name
  )
  first = builder.path("Int32", first_start)
  second = builder.path("String", second_start)
  arms = reverse_arms ? [second, first] : [first, second]
  union = builder.append(
    AdamasV2::SyntaxNodeKind::UnionType,
    builder.span(first_start, second_end),
    arms
  )
  declaration = builder.append(
    AdamasV2::SyntaxNodeKind::TypeDeclaration,
    builder.span(target_start, second_end),
    [target, union]
  )
  body = builder.append(
    AdamasV2::SyntaxNodeKind::NominalBody,
    builder.span(target_start, second_end),
    [declaration]
  )
  owner_name = builder.path("Cell", class_name_start)
  owner = builder.append(
    AdamasV2::SyntaxNodeKind::ClassDef,
    builder.span(class_start, class_end_start + "end".bytesize.to_i64),
    [owner_name, body],
    end_span: builder.span(class_end_start, class_end_start + "end".bytesize.to_i64)
  )
  {builder, owner}
end

private def stored_field_union_guard_rejects_tree(
  source : String,
  label : String,
  target_name : String = "@value",
  reverse_arms : Bool = false,
) : Nil
  builder, root = stored_field_union_guard_tree(source, label, target_name, reverse_arms)
  expect_raises(ArgumentError) { builder.finish(root) }
end

private def stored_field_union_guard_rejects_owner_route(
  source : String,
  label : String,
) : Nil
  builder, root = stored_field_union_guard_tree(source, label)
  error = expect_raises(ArgumentError) { builder.finish(root) }
  error.message.not_nil!.should contain("typed nominal declaration requires the authenticated final NominalBody of a ClassDef/ModuleDef")
end

private def stored_field_union_guard_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("stored-field-union-guard", "mem://stored-field-union-guard/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

describe "nominal stored-field flat Union source guards" do
  it "rejects a direct-shaped field whose source is inside an omitted method or conditional" do
    {
      {"method", "class Cell\n  def read\n    @value : Int32 | String\n  end\nend\n"},
      {"conditional", "class Cell\n  if ready\n    @value : Int32 | String\n  end\nend\n"},
    }.each do |label, source|
      stored_field_union_guard_rejects_owner_route(source, "hidden-#{label}")
    end
  end

  it "rejects class, field, and terminator spellings donated only by comments" do
    source = "# class Cell\n# @value : Int32 | String\n# end\n"
    stored_field_union_guard_rejects_tree(source, "comment-only-route")
  end

  it "rejects a field spelling borrowed from a comment inside a real class" do
    source = "class Cell\n  # @value : Int32 | String\nend\n"
    stored_field_union_guard_rejects_owner_route(source, "comment-field-donor")
  end

  it "rejects a forged direct field without a header-to-body separator" do
    source = "class Cell @value : Int32 | String end"
    stored_field_union_guard_rejects_owner_route(source, "missing-header-separator")
  end

  it "rejects a forged target name and reversed source-owned Path arms" do
    source = "class Cell\n  @value : Int32 | String\nend\n"
    stored_field_union_guard_rejects_tree(source, "target-name", "@other")
    stored_field_union_guard_rejects_tree(source, "arm-order", reverse_arms: true)
  end

  it "admits nullable, compound, and grouped stored-field types through common type slots" do
    {
      {"nullable-arm", "class Cell\n  @value : Int32? | String\nend\n", AdamasV2::SyntaxNodeKind::UnionType, AdamasV2::SyntaxNodeKind::NilableType},
      {"compound-arm", "class Cell\n  @value : Array(Int32) | String\nend\n", AdamasV2::SyntaxNodeKind::UnionType, AdamasV2::SyntaxNodeKind::GenericType},
      {"grouped-union", "class Cell\n  @value : (Int32 | String)\nend\n", AdamasV2::SyntaxNodeKind::GroupedType, AdamasV2::SyntaxNodeKind::UnionType},
    }.each do |label, source, expected_root_kind, expected_nested_kind|
      result = stored_field_union_guard_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      owner = tree.resolve(tree.root)
      owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      body = tree.resolve(owner.children.last)
      body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
      declaration = tree.resolve(body.children.first)
      declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
      tree.resolve(declaration.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
      type = tree.resolve(declaration.children.last)
      type.kind.should eq(expected_root_kind)
      nested = tree.resolve(type.children.first)
      nested.kind.should eq(expected_nested_kind)
    end
  end
end
