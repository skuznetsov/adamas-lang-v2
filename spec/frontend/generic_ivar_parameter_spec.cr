require "../spec_helper"

private def generic_ivar_parameter_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-ivar-parameter", "mem://generic-ivar-parameter/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def generic_ivar_parameter_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def generic_ivar_parameter_assert_direct_owner(
  tree : AdamasV2::SyntaxTree,
  method_name : String,
  parameter_name : String,
  owner_kind : AdamasV2::SyntaxNodeKind = AdamasV2::SyntaxNodeKind::ClassDef,
) : AdamasV2::SyntaxNode
  nominal = tree.resolve(tree.root)
  nominal.kind.should eq(owner_kind)
  nominal.children.size.should eq(2)
  body = tree.resolve(nominal.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
  nominal.children.last.should eq(body.ref)

  method = tree.nodes.find { |node| node.kind.method_def? && node.name == method_name }.not_nil!
  body.children.should contain(method.ref)
  method.children.size.should eq(2)
  signature = tree.resolve(method.children.first)
  signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
  parameter = tree.nodes.find do |node|
    node.kind.instance_variable_parameter? && node.name == parameter_name
  end.not_nil!
  name_span = parameter.name_span.not_nil!
  String.new(tree.revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq("@#{parameter_name}")
  signature.children.should contain(parameter.ref)
  parameter.children.size.should eq(1)
  parameter
end

describe "generic restrictions on nominal instance-variable parameters" do
  it "admits a Generic restriction on a direct non-initialize nominal method parameter" do
    source = "class Box\n  def build(@items : Array(Int32))\n  end\nend\n"
    result = generic_ivar_parameter_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = generic_ivar_parameter_assert_direct_owner(tree, "build", "items")
    generic = tree.resolve(parameter.children.first)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_ivar_parameter_text(tree, generic).should eq("Array(Int32)")
    generic.children.size.should eq(2)
    generic_ivar_parameter_text(tree, tree.resolve(generic.children.first)).should eq("Array")
    generic_ivar_parameter_text(tree, tree.resolve(generic.children.last)).should eq("Int32")
  end

  it "admits a Generic restriction on a direct ModuleDef method parameter" do
    source = "module Collection\n  def build(@items : Array(Int32))\n  end\nend\n"
    result = generic_ivar_parameter_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = generic_ivar_parameter_assert_direct_owner(
      tree,
      "build",
      "items",
      AdamasV2::SyntaxNodeKind::ModuleDef
    )
    restriction = tree.resolve(parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_ivar_parameter_text(tree, restriction).should eq("Array(Int32)")
  end

  it "admits recursively nested Generic and Nilable restrictions without composition" do
    source = "class Box\n  def initialize(@entry : Hash(String, Array(Int32?))?)\n  end\nend\n"
    result = generic_ivar_parameter_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = generic_ivar_parameter_assert_direct_owner(tree, "initialize", "entry")
    outer = tree.resolve(parameter.children.first)
    outer.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    generic_ivar_parameter_text(tree, outer).should eq("Hash(String, Array(Int32?))?")
    hash = tree.resolve(outer.children.first)
    hash.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    hash.children.size.should eq(3)
    array = tree.resolve(hash.children.last)
    array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    array.children.size.should eq(2)
    nullable = tree.resolve(array.children.last)
    nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.resolve(nullable.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "resets Generic parameter facts before parsing following ordinary parameters" do
    source = "class Box\n  def build(@items : Array(Int32), limit : Array(Int32)? = nil)\n  end\nend\n"
    result = generic_ivar_parameter_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = generic_ivar_parameter_assert_direct_owner(tree, "build", "items")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "build" }.not_nil!
    signature = tree.resolve(method.children.first)
    signature.children.size.should eq(2)
    signature.children.first.should eq(parameter.ref)
    ordinary = tree.resolve(signature.children.last)
    ordinary.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    ordinary.name.should eq("limit")
    ordinary.children.size.should eq(2)
    ordinary_type = tree.resolve(ordinary.children.first)
    ordinary_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.resolve(ordinary_type.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(ordinary.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
  end
end
