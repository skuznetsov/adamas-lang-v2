require "../spec_helper"

private def generic_type_syntax_red_result(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-type-syntax-red", "mem://generic-type-syntax/red", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def generic_type_syntax_text(source : String, node : AdamasV2::SyntaxNode) : String
  String.new(source.to_slice[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def generic_type_syntax_assert_path_name(
  tree : AdamasV2::SyntaxTree,
  source : String,
  path_ref : AdamasV2::NodeRef,
  expected_name : String,
)
  path = tree.resolve(path_ref)
  path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  path.children.size.should eq(1)
  segment = tree.resolve(path.children.first)
  segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
  segment.name.should eq(expected_name)
  generic_type_syntax_text(source, path).should eq(expected_name)
  generic_type_syntax_text(source, segment).should eq(expected_name)
end

describe "generic type syntax in nominal declarations" do
  it "parses a generic method parameter type" do
    source = "class Box\n  def take(items : Array(String))\n    items\n  end\nend\n"
    result = generic_type_syntax_red_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  end

  it "parses a generic method result type" do
    source = "class Box\n  def items : Array(String)\n    1\n  end\nend\n"
    result = generic_type_syntax_red_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  end

  it "parses nested generic applications in a method parameter type" do
    source = "class Box\n  def take(values : Hash(String, Array(Int32)))\n    values\n  end\nend\n"
    result = generic_type_syntax_red_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  end

  it "keeps measured numeric arguments as ordered NumberLiteral children of common generic types" do
    source = <<-CR
      alias ByteBuffer = StaticArray(UInt8, 128)
      alias ByteBufferU8 = StaticArray(UInt8, 128_u8)
      alias ByteBufferHex = StaticArray(UInt8, 0x80)
      alias NestedBuffer = Array(StaticArray(UInt8, 128))
      alias SignedCapacity = Box(-128)
      alias FloatCapacity = Box(1.5)
      alias Callback = Proc(StaticArray(UInt8, 128), String)
      CR
    result = generic_type_syntax_red_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    {
      {"StaticArray(UInt8, 128)", "StaticArray", "128", 3, 2},
      {"StaticArray(UInt8, 128_u8)", "StaticArray", "128_u8", 3, 2},
      {"StaticArray(UInt8, 0x80)", "StaticArray", "0x80", 3, 2},
      {"Box(-128)", "Box", "-128", 2, 1},
      {"Box(1.5)", "Box", "1.5", 2, 1},
    }.each do |type_text, base_name, numeric_text, child_count, numeric_index|
      application = tree.nodes.find do |node|
        node.kind.generic_type? && generic_type_syntax_text(source, node) == type_text
      end.not_nil!
      application.children.size.should eq(child_count), type_text
      generic_type_syntax_assert_path_name(tree, source, application.children.first, base_name)
      if child_count == 3
        generic_type_syntax_assert_path_name(tree, source, application.children[1], "UInt8")
      end
      literal = tree.resolve(application.children[numeric_index])
      literal.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), type_text
      generic_type_syntax_text(source, literal).should eq(numeric_text), type_text
      if integer = literal.integer_literal
        integer.raw_spelling.should eq(numeric_text), type_text
      else
        literal.float_literal.not_nil!.raw_spelling.should eq(numeric_text), type_text
      end
      type_start = source.index(type_text).not_nil!.to_i64
      literal_offset = type_text.index(numeric_text).not_nil!.to_i64
      literal.span.start_byte.should eq(type_start + literal_offset), type_text
    end

    nested = tree.nodes.find do |node|
      node.kind.generic_type? && generic_type_syntax_text(source, node) == "Array(StaticArray(UInt8, 128))"
    end.not_nil!
    nested.children.size.should eq(2)
    static_array = tree.resolve(nested.children.last)
    static_array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_type_syntax_text(source, static_array).should eq("StaticArray(UInt8, 128)")
    tree.resolve(static_array.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    callback = tree.nodes.find do |node|
      node.kind.generic_type? && generic_type_syntax_text(source, node) == "Proc(StaticArray(UInt8, 128), String)"
    end.not_nil!
    callback.children.size.should eq(3)
    nested_callback_input = tree.resolve(callback.children[1])
    nested_callback_input.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(nested_callback_input.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  end

  it "publishes ordered, payload-free GenericType children with exact application spans" do
    source = "class Box\n  def take(values : Hash(String, Array(Int32)))\n    values\n  end\nend\n"
    result = generic_type_syntax_red_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = tree.nodes.find do |node|
      node.kind.generic_type? && generic_type_syntax_text(source, node) == "Hash(String, Array(Int32))"
    end.not_nil!
    outer.name.should be_nil
    outer.value.should be_nil
    outer.call_form.should be_nil
    outer.path_is_absolute.should be_false
    outer.is_struct.should be_false
    outer.is_abstract.should be_false
    outer.children.size.should eq(3)

    base = tree.resolve(outer.children[0])
    first_argument = tree.resolve(outer.children[1])
    nested_argument = tree.resolve(outer.children[2])
    base.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    first_argument.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    nested_argument.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_type_syntax_text(source, nested_argument).should eq("Array(Int32)")
    nested_argument.children.size.should eq(2)
    tree.resolve(nested_argument.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(nested_argument.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "represents nullable generic applications with existing NilableType wrappers" do
    source = "class Box\n  def take(value : Array(Int32?)?)\n    value\n  end\nend\n"
    result = generic_type_syntax_red_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = tree.nodes.find do |node|
      node.kind.nilable_type? && generic_type_syntax_text(source, node) == "Array(Int32?)?"
    end.not_nil!
    outer.children.size.should eq(1)
    application = tree.resolve(outer.children.first)
    application.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_type_syntax_text(source, application).should eq("Array(Int32?)")
    argument = tree.resolve(application.children.last)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.resolve(argument.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "admits a Generic application only in a direct self-method parameter slot" do
    source = "class Box\n  def self.take(values : Array(Array(Int32?)?)?) : Int32\n    1\n  end\nend\n"
    result = generic_type_syntax_red_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "take" }.not_nil!
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    signature.children.size.should eq(2)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("values")
    parameter_type = tree.resolve(parameter.children.first)
    parameter_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    generic_type_syntax_text(source, parameter_type).should eq("Array(Array(Int32?)?)?")
    outer_application = tree.resolve(parameter_type.children.first)
    outer_application.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_type_syntax_text(source, outer_application).should eq("Array(Array(Int32?)?)")
    outer_application.children.size.should eq(2)
    generic_type_syntax_assert_path_name(tree, source, outer_application.children.first, "Array")
    nested_nullable = tree.resolve(outer_application.children.last)
    nested_nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    generic_type_syntax_text(source, nested_nullable).should eq("Array(Int32?)?")
    nested_application = tree.resolve(nested_nullable.children.first)
    nested_application.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_type_syntax_text(source, nested_application).should eq("Array(Int32?)")
    nested_application.children.size.should eq(2)
    generic_type_syntax_assert_path_name(tree, source, nested_application.children.first, "Array")
    nested_argument = tree.resolve(nested_application.children.last)
    nested_argument.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    generic_type_syntax_text(source, nested_argument).should eq("Int32?")
    generic_type_syntax_assert_path_name(tree, source, nested_argument.children.first, "Int32")
    tree.resolve(signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.nodes.count(&.kind.generic_type?).should eq(2)
  end

  it "admits a Generic application only in the final direct self-method result slot" do
    source = "class Box\n  def self.rows : Array(Array(Int32?)?)?\n    1\n  end\nend\n"
    result = generic_type_syntax_red_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "rows" }.not_nil!
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    signature.children.size.should eq(1)
    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    generic_type_syntax_text(source, result_type).should eq("Array(Array(Int32?)?)?")
    outer_application = tree.resolve(result_type.children.first)
    outer_application.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_type_syntax_text(source, outer_application).should eq("Array(Array(Int32?)?)")
    outer_application.children.size.should eq(2)
    generic_type_syntax_assert_path_name(tree, source, outer_application.children.first, "Array")
    nested_nullable = tree.resolve(outer_application.children.last)
    nested_nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    generic_type_syntax_text(source, nested_nullable).should eq("Array(Int32?)?")
    nested_application = tree.resolve(nested_nullable.children.first)
    nested_application.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic_type_syntax_text(source, nested_application).should eq("Array(Int32?)")
    nested_application.children.size.should eq(2)
    generic_type_syntax_assert_path_name(tree, source, nested_application.children.first, "Array")
    nested_argument = tree.resolve(nested_application.children.last)
    nested_argument.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    generic_type_syntax_text(source, nested_argument).should eq("Int32?")
    generic_type_syntax_assert_path_name(tree, source, nested_argument.children.first, "Int32")
    tree.nodes.count(&.kind.generic_type?).should eq(2)
  end
end
