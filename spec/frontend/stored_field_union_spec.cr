require "../spec_helper"

private def stored_field_union_parse(source : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("stored-field-union", "mem://stored-field-union/class-field", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def stored_field_union_assert_span(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
  expected : String,
) : Nil
  node.span.validate_for!(tree.revision)
  node.span.end_byte.should eq(node.span.start_byte + expected.bytesize)
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i]).should eq(expected)
end

private def stored_field_union_path_names(
  tree : AdamasV2::SyntaxTree,
  path_ref : AdamasV2::NodeRef,
) : Array(String)
  path = tree.resolve(path_ref)
  path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  path.children.map { |segment_ref| tree.resolve(segment_ref).name.not_nil! }
end

private def stored_field_union_assert_declaration(
  tree : AdamasV2::SyntaxTree,
  declaration : AdamasV2::SyntaxNode,
  target_spelling : String,
  union_spelling : String,
  arm_spellings : Array(String),
) : Nil
  declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
  declaration.children.size.should eq(2)
  stored_field_union_assert_span(tree, declaration, "#{target_spelling} : #{union_spelling}")

  target = tree.resolve(declaration.children.first)
  target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
  stored_field_union_assert_span(tree, target, target_spelling)

  union = tree.resolve(declaration.children.last)
  union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
  stored_field_union_assert_span(tree, union, union_spelling)
  union.children.size.should eq(arm_spellings.size)
  arm_spellings.each_with_index do |spelling, index|
    arm = tree.resolve(union.children[index])
    arm.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    stored_field_union_assert_span(tree, arm, spelling)
  end
end

describe "nominal stored-field flat unions" do
  it "admits a direct class field with source-owned Path arms" do
    source = "class Cell\n  @value : Int32 | String\nend\n"
    revision, result = stored_field_union_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.revision.should eq(revision)

    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    owner.children.size.should eq(2)
    owner_name = tree.resolve(owner.children.first)
    owner_name.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    stored_field_union_assert_span(tree, owner_name, "Cell")

    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)
    declaration = tree.resolve(body.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    declaration.children.size.should eq(2)
    stored_field_union_assert_span(tree, declaration, "@value : Int32 | String")

    target = tree.resolve(declaration.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@value")
    stored_field_union_assert_span(tree, target, "@value")

    union = tree.resolve(declaration.children.last)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    stored_field_union_assert_span(tree, union, "Int32 | String")
    union.children.size.should eq(2)
    ["Int32", "String"].each_with_index do |spelling, index|
      arm = tree.resolve(union.children[index])
      arm.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      stored_field_union_assert_span(tree, arm, spelling)
    end
  end

  it "admits a semicolon-separated direct field" do
    source = "class Cell; @value : Int32 | String; end\n"
    _revision, result = stored_field_union_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)
    stored_field_union_assert_declaration(
      tree,
      tree.resolve(body.children.first),
      "@value",
      "Int32 | String",
      ["Int32", "String"]
    )
  end

  it "admits a direct module field with source-owned Path arms" do
    source = "module Cache\n  @entry : String | Bytes\nend\n"
    _revision, result = stored_field_union_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    stored_field_union_path_names(tree, owner.children.first).should eq(["Cache"])
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)
    stored_field_union_assert_declaration(
      tree,
      tree.resolve(body.children.first),
      "@entry",
      "String | Bytes",
      ["String", "Bytes"]
    )
  end

  it "admits direct fields in nested generic abstract classes and structs" do
    source = "module Outer\n  private abstract class Box(T)\n    @item : T | String\n  end\n  struct Value\n    @code : Int32 | UInt32\n  end\nend\n"
    _revision, result = stored_field_union_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    module_node = tree.nodes.find(&.kind.module_def?).not_nil!
    stored_field_union_path_names(tree, module_node.children.first).should eq(["Outer"])

    box = tree.nodes.find { |node| node.kind.class_def? && node.is_abstract }.not_nil!
    box.is_struct.should be_false
    stored_field_union_path_names(tree, box.children.first).should eq(["Box"])
    box_body = tree.resolve(box.children.last)
    box_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    box_body.children.size.should eq(1)
    stored_field_union_assert_declaration(
      tree,
      tree.resolve(box_body.children.first),
      "@item",
      "T | String",
      ["T", "String"]
    )

    value = tree.nodes.find { |node| node.kind.class_def? && node.is_struct }.not_nil!
    value.is_abstract.should be_false
    stored_field_union_path_names(tree, value.children.first).should eq(["Value"])
    value_body = tree.resolve(value.children.last)
    value_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    value_body.children.size.should eq(1)
    stored_field_union_assert_declaration(
      tree,
      tree.resolve(value_body.children.first),
      "@code",
      "Int32 | UInt32",
      ["Int32", "UInt32"]
    )
  end

  it "preserves observed stored-field annotations as source-owned flat unions" do
    source = "class LexedRevision\n @eof : SourceSpan | RawByteRange\n @origin : Adamas::SourceSpan | Adamas::RawByteRange | Nil\nend\n"
    _revision, result = stored_field_union_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    stored_field_union_path_names(tree, owner.children.first).should eq(["LexedRevision"])
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(2)
    stored_field_union_assert_declaration(
      tree,
      tree.resolve(body.children[0]),
      "@eof",
      "SourceSpan | RawByteRange",
      ["SourceSpan", "RawByteRange"]
    )
    stored_field_union_assert_declaration(
      tree,
      tree.resolve(body.children[1]),
      "@origin",
      "Adamas::SourceSpan | Adamas::RawByteRange | Nil",
      ["Adamas::SourceSpan", "Adamas::RawByteRange", "Nil"]
    )
    origin_declaration = tree.resolve(body.children[1])
    origin_union = tree.resolve(origin_declaration.children.last)
    stored_field_union_path_names(tree, origin_union.children[0]).should eq(["Adamas", "SourceSpan"])
    stored_field_union_path_names(tree, origin_union.children[1]).should eq(["Adamas", "RawByteRange"])
  end

  it "refuses line breaks or comments in the flat stored-field corridor" do
    {
      {"newline-after-colon", "class Cell\n  @value :\n    Int32 | String\nend\n"},
      {"comment-after-colon", "class Cell\n  @value : # type follows\n    Int32 | String\nend\n"},
      {"newline-around-pipe", "class Cell\n  @value : Int32\n    | String\nend\n"},
      {"comment-around-pipe", "class Cell\n  @value : Int32 # first arm\n    | String\nend\n"},
    }.each do |label, source|
      _revision, result = stored_field_union_parse(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil
    end
  end

  it "rejects malformed double-pipe unions independently of recursive type admission" do
    _revision, result = stored_field_union_parse("class Cell\n  @value : Int32 || String\nend\n")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
    result.root.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
  end

  it "admits a union nested under a stored field generic type argument" do
    source = "class Cell\n  @items : Array(Int32 | String)\nend\n"
    revision, result = stored_field_union_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)
    declaration = tree.resolve(body.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    declaration.children.size.should eq(2)
    stored_field_union_assert_span(tree, declaration, "@items : Array(Int32 | String)")

    target = tree.resolve(declaration.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@items")
    stored_field_union_assert_span(tree, target, "@items")

    generic = tree.resolve(declaration.children.last)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    stored_field_union_assert_span(tree, generic, "Array(Int32 | String)")
    generic.children.size.should eq(2)
    stored_field_union_path_names(tree, generic.children.first).should eq(["Array"])
    union = tree.resolve(generic.children.last)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    stored_field_union_assert_span(tree, union, "Int32 | String")
    union.children.size.should eq(2)
    ["Int32", "String"].each_with_index do |spelling, index|
      arm = tree.resolve(union.children[index])
      arm.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      stored_field_union_assert_span(tree, arm, spelling)
    end
    tree.nodes.each { |node| node.span.validate_for!(revision) }
  end
end
