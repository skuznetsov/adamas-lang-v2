require "../spec_helper"

private def generic_annotation_owner_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-annotation-owner", "mem://generic-annotation-owner/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def generic_annotation_owner_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def generic_annotation_owner_assert_member(
  tree : AdamasV2::SyntaxTree,
  member_ref : AdamasV2::NodeRef,
  target_name : String,
  getter : Bool = false,
) : Nil
  member = tree.resolve(member_ref)
  declaration = if getter
                  member.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
                  member.name.should eq("getter")
                  member.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
                  member.children.size.should eq(1)
                  tree.resolve(member.children.first)
                else
                  member
                end

  declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
  declaration.children.size.should eq(2)
  target = tree.resolve(declaration.children.first)
  target.name.should eq(target_name)
  target.children.should be_empty
  application = tree.resolve(declaration.children.last)
  application.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
  application.children.size.should eq(2)
end

describe "generic annotations on stored fields and typed getters" do
  it "admits a direct class field and keeps GenericType under its TypeDeclaration" do
    source = "class Box\n  @items : Array(NodeRef)\nend\n"
    result = generic_annotation_owner_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    owner.children.size.should eq(2)
    tree.resolve(owner.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)
    declaration = tree.resolve(body.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    generic_annotation_owner_text(tree, declaration).should eq("@items : Array(NodeRef)")
    declaration.children.size.should eq(2)

    target = tree.resolve(declaration.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@items")
    target.children.should be_empty

    application = tree.resolve(declaration.children.last)
    application.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_annotation_owner_text(tree, application).should eq("Array(NodeRef)")
    application.children.size.should eq(2)
    generic_annotation_owner_text(tree, tree.resolve(application.children[0])).should eq("Array")
    generic_annotation_owner_text(tree, tree.resolve(application.children[1])).should eq("NodeRef")
  end

  it "admits a direct class getter and keeps GenericType under its exact implicit getter call" do
    source = "class Box\n  getter items : Array(NodeRef)\nend\n"
    result = generic_annotation_owner_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    owner.children.size.should eq(2)

    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)
    getter = tree.resolve(body.children.first)
    getter.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    getter.name.should eq("getter")
    getter.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    getter.children.size.should eq(1)
    generic_annotation_owner_text(tree, getter).should eq("getter items : Array(NodeRef)")

    declaration = tree.resolve(getter.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    generic_annotation_owner_text(tree, declaration).should eq("items : Array(NodeRef)")
    declaration.children.size.should eq(2)
    target = tree.resolve(declaration.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("items")
    target.children.should be_empty

    application = tree.resolve(declaration.children.last)
    application.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_annotation_owner_text(tree, application).should eq("Array(NodeRef)")
    application.children.size.should eq(2)
    generic_annotation_owner_text(tree, tree.resolve(application.children[0])).should eq("Array")
    generic_annotation_owner_text(tree, tree.resolve(application.children[1])).should eq("NodeRef")
  end

  it "admits a nested qualified nullable generic on a direct module field" do
    source = "module Box\n  @items : Hash(String, Array(::AdamasV2::NodeRef?))?\nend\n"
    result = generic_annotation_owner_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    owner.children.size.should eq(2)
    tree.resolve(owner.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)
    declaration = tree.resolve(body.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    generic_annotation_owner_text(tree, declaration).should eq("@items : Hash(String, Array(::AdamasV2::NodeRef?))?")
    declaration.children.size.should eq(2)
    target = tree.resolve(declaration.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@items")

    outer_nullable = tree.resolve(declaration.children.last)
    outer_nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    generic_annotation_owner_text(tree, outer_nullable).should eq("Hash(String, Array(::AdamasV2::NodeRef?))?")
    outer_nullable.children.size.should eq(1)
    hash = tree.resolve(outer_nullable.children.first)
    hash.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_annotation_owner_text(tree, hash).should eq("Hash(String, Array(::AdamasV2::NodeRef?))")
    hash.children.size.should eq(3)
    generic_annotation_owner_text(tree, tree.resolve(hash.children[0])).should eq("Hash")
    generic_annotation_owner_text(tree, tree.resolve(hash.children[1])).should eq("String")

    array = tree.resolve(hash.children[2])
    array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_annotation_owner_text(tree, array).should eq("Array(::AdamasV2::NodeRef?)")
    array.children.size.should eq(2)
    generic_annotation_owner_text(tree, tree.resolve(array.children[0])).should eq("Array")
    inner_nullable = tree.resolve(array.children[1])
    inner_nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    inner_nullable.children.size.should eq(1)
    qualified_path = tree.resolve(inner_nullable.children.first)
    qualified_path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    qualified_path.path_is_absolute.should be_true
    generic_annotation_owner_text(tree, qualified_path).should eq("::AdamasV2::NodeRef")
    qualified_path.children.map { |segment| tree.resolve(segment).name.not_nil! }.should eq(["AdamasV2", "NodeRef"])
  end

  it "admits a direct module getter with the exact getter-call and type-declaration ancestry" do
    source = "module Box\n  getter items : Array(NodeRef)\nend\n"
    result = generic_annotation_owner_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    owner.children.size.should eq(2)

    body = tree.resolve(owner.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)
    getter = tree.resolve(body.children.first)
    getter.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    getter.name.should eq("getter")
    getter.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    getter.children.size.should eq(1)
    generic_annotation_owner_text(tree, getter).should eq("getter items : Array(NodeRef)")

    declaration = tree.resolve(getter.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    generic_annotation_owner_text(tree, declaration).should eq("items : Array(NodeRef)")
    declaration.children.size.should eq(2)
    target = tree.resolve(declaration.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("items")
    target.children.should be_empty

    application = tree.resolve(declaration.children.last)
    application.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_annotation_owner_text(tree, application).should eq("Array(NodeRef)")
    application.children.size.should eq(2)
    generic_annotation_owner_text(tree, tree.resolve(application.children[0])).should eq("Array")
    generic_annotation_owner_text(tree, tree.resolve(application.children[1])).should eq("NodeRef")
  end

  it "preserves generic direct fields on structs" do
    result = generic_annotation_owner_parse("struct Box\n  @items : Array(NodeRef)\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    owner.is_struct.should be_true
    owner.is_abstract.should be_false
    tree.resolve(owner.children.last).tap do |body|
      body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
      body.children.size.should eq(1)
      generic_annotation_owner_assert_member(tree, body.children.first, "@items")
    end
  end

  it "preserves generic direct getters on structs" do
    result = generic_annotation_owner_parse("struct Box\n  getter items : Array(NodeRef)\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    owner.is_struct.should be_true
    owner.is_abstract.should be_false
    tree.resolve(owner.children.last).tap do |body|
      body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
      body.children.size.should eq(1)
      generic_annotation_owner_assert_member(tree, body.children.first, "items", getter: true)
    end
  end

  it "preserves generic direct fields on abstract classes" do
    result = generic_annotation_owner_parse("abstract class Box\n  @items : Array(NodeRef)\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    owner.is_struct.should be_false
    owner.is_abstract.should be_true
    tree.resolve(owner.children.last).tap do |body|
      body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
      body.children.size.should eq(1)
      generic_annotation_owner_assert_member(tree, body.children.first, "@items")
    end
  end

  it "preserves generic direct getters on abstract classes" do
    result = generic_annotation_owner_parse("abstract class Box\n  getter items : Array(NodeRef)\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    owner = tree.resolve(tree.root)
    owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    owner.is_struct.should be_false
    owner.is_abstract.should be_true
    tree.resolve(owner.children.last).tap do |body|
      body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
      body.children.size.should eq(1)
      generic_annotation_owner_assert_member(tree, body.children.first, "items", getter: true)
    end
  end

  it "keeps generic class header roles ordered beside field, getter, and private module ownership" do
    source = "class Box(T) < Base\n  @items : Array(T)\n  getter items : Array(T)\nend\nprivate module Hidden\n  @items : Array(NodeRef)\n  getter items : Array(NodeRef)\nend\n"
    result = generic_annotation_owner_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    root.children.size.should eq(2)

    box = tree.resolve(root.children[0])
    box.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    box.is_struct.should be_false
    box.is_abstract.should be_false
    box.children.size.should eq(4)
    box_header = box.children.map { |ref| tree.resolve(ref).kind }
    box_header.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::TypeParameterList,
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::NominalBody,
    ])
    box_body = tree.resolve(box.children[3])
    box_body.children.size.should eq(2)
    generic_annotation_owner_assert_member(tree, box_body.children[0], "@items")
    generic_annotation_owner_assert_member(tree, box_body.children[1], "items", getter: true)

    wrapper = tree.resolve(root.children[1])
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    wrapper.children.size.should eq(1)
    hidden = tree.resolve(wrapper.children.first)
    hidden.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    hidden.children.size.should eq(2)
    hidden_body = tree.resolve(hidden.children.last)
    hidden_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    hidden_body.children.size.should eq(2)
    generic_annotation_owner_assert_member(tree, hidden_body.children[0], "@items")
    generic_annotation_owner_assert_member(tree, hidden_body.children[1], "items", getter: true)
  end
end
