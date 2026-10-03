require "../spec_helper"

private def trailing_parameter_comma_result(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("trailing-parameter-comma", "mem://trailing-parameter-comma/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def trailing_parameter_comma_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def trailing_parameter_comma_assert_method(
  source : String,
  signature_text : String,
  parameter_names : Array(String),
  parameter_texts : Array(String),
  restriction_texts : Array(String?),
  default_value_texts : Array(String?),
  result_type : String,
  receiver : Bool = false,
  body_binding_name : String? = nil,
) : Nil
  parameter_names.size.should eq(parameter_texts.size)
  parameter_names.size.should eq(restriction_texts.size)
  parameter_names.size.should eq(default_value_texts.size)

  result = trailing_parameter_comma_result(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  tree.nodes.count(&.kind.method_def?).should eq(1)

  method = tree.nodes.find(&.kind.method_def?).not_nil!
  method.name.should eq("f")
  method.children.size.should eq(receiver ? 3 : 2)
  signature_index = receiver ? 1 : 0
  if receiver
    receiver_node = tree.resolve(method.children.first)
    receiver_node.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
  end

  signature = tree.resolve(method.children[signature_index])
  signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
  signature_start = source.index(signature_text).not_nil!.to_i64
  signature.span.start_byte.should eq(signature_start)
  signature.span.end_byte.should eq(signature_start + signature_text.bytesize)
  signature.span.validate_for!(result.revision)
  trailing_parameter_comma_text(result, signature.span).should eq(signature_text)
  signature.children.size.should eq(parameter_names.size + 1)

  parameter_names.each_with_index do |expected_name, index|
    parameter = tree.resolve(signature.children[index])
    parameter.name.should eq(expected_name)
    expected_kind = if parameter_texts[index].starts_with?("@")
                      AdamasV2::SyntaxNodeKind::InstanceVariableParameter
                    else
                      AdamasV2::SyntaxNodeKind::MethodParameter
                    end
    parameter.kind.should eq(expected_kind)
    parameter.span.validate_for!(result.revision)
    trailing_parameter_comma_text(result, parameter.span).should eq(parameter_texts[index])
    name_span = parameter.name_span.not_nil!
    name_span.validate_for!(result.revision)
    trailing_parameter_comma_text(result, name_span).should eq(
      parameter_texts[index].starts_with?("@") ? "@#{expected_name}" : expected_name
    )

    restriction_text = restriction_texts[index]
    default_text = default_value_texts[index]
    expected_children = (restriction_text ? 1 : 0) + (default_text ? 1 : 0)
    parameter.children.size.should eq(expected_children)

    if expected_restriction = restriction_text
      restriction = tree.resolve(parameter.children.first)
      if expected_restriction.starts_with?("Array(") || expected_restriction.starts_with?("Hash(")
        restriction.kind.to_s.should eq("GenericType")
      else
        restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      end
      trailing_parameter_comma_text(result, restriction.span).should eq(expected_restriction)
    end

    if expected_default = default_text
      default = tree.resolve(parameter.children.last)
      default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
      default.children.size.should eq(1)
      trailing_parameter_comma_text(result, default.span).should eq("= #{expected_default}")
    end
  end

  result_node = tree.resolve(signature.children.last)
  result_node.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  trailing_parameter_comma_text(result, result_node.span).should eq(result_type)

  if expected_binding = body_binding_name
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    bound_value = tree.nodes.find do |node|
      node.kind.var? && node.name == expected_binding &&
        node.span.start_byte >= signature.span.end_byte &&
        node.span.start_byte >= body.span.start_byte && node.span.end_byte <= body.span.end_byte
    end
    bound_value.should_not be_nil
  end
end

describe "trailing commas in nominal method parameter lists" do
  it "admits one ordinary typed parameter before the final comma" do
    source = "class Box\n  def f(value : Int32,) : Int32\n    value\n  end\nend\n"
    trailing_parameter_comma_assert_method(
      source,
      "(value : Int32,) : Int32",
      ["value"], ["value : Int32"], ["Int32"] of String?, [nil] of String?, "Int32",
      body_binding_name: "value"
    )
  end

  it "preserves parameter order in a two-parameter typed list" do
    source = "class Box\n  def f(first : Int32, second : String,) : Int32\n    first\n  end\nend\n"
    trailing_parameter_comma_assert_method(
      source,
      "(first : Int32, second : String,) : Int32",
      ["first", "second"], ["first : Int32", "second : String"], ["Int32", "String"] of String?, [nil, nil] of String?, "Int32",
      body_binding_name: "first"
    )
  end

  it "keeps a generic parameter as one ordered restriction" do
    source = "class Box\n  def f(values : Array(Int32),) : Int32\n    1\n  end\nend\n"
    trailing_parameter_comma_assert_method(
      source,
      "(values : Array(Int32),) : Int32",
      ["values"], ["values : Array(Int32)"], ["Array(Int32)"] of String?, [nil] of String?, "Int32"
    )
  end

  it "preserves the same-line default child with a final comma" do
    source = "class Box\n  def f(value : Int32 = 1,) : Int32\n    value\n  end\nend\n"
    trailing_parameter_comma_assert_method(
      source,
      "(value : Int32 = 1,) : Int32",
      ["value"], ["value : Int32 = 1"], ["Int32"] of String?, ["1"] of String?, "Int32",
      body_binding_name: "value"
    )
  end

  it "preserves an untyped parameter form with a final comma" do
    source = "class Box\n  def f(value,) : Int32\n    1\n  end\nend\n"
    trailing_parameter_comma_assert_method(
      source,
      "(value,) : Int32",
      ["value"], ["value"], [nil] of String?, [nil] of String?, "Int32"
    )
  end

  it "preserves an instance-variable parameter restriction" do
    source = "class Box\n  def f(@value : Int32,) : Int32\n    @value\n  end\nend\n"
    trailing_parameter_comma_assert_method(
      source,
      "(@value : Int32,) : Int32",
      ["value"], ["@value : Int32"], ["Int32"] of String?, [nil] of String?, "Int32"
    )
  end

  it "admits the same typed parameter form in a module body" do
    source = "module Box\n  def f(value : Int32,) : Int32\n    value\n  end\nend\n"
    trailing_parameter_comma_assert_method(
      source,
      "(value : Int32,) : Int32",
      ["value"], ["value : Int32"], ["Int32"] of String?, [nil] of String?, "Int32",
      body_binding_name: "value"
    )
  end

  it "admits a direct private method member" do
    source = "class Box\n  private def f(value : Int32,) : Int32\n    value\n  end\nend\n"
    trailing_parameter_comma_assert_method(
      source,
      "(value : Int32,) : Int32",
      ["value"], ["value : Int32"], ["Int32"] of String?, [nil] of String?, "Int32",
      body_binding_name: "value"
    )
  end

  it "admits an existing typed receiver method form" do
    source = "class Box\n  def self.f(value : Int32,) : Int32\n    value\n  end\nend\n"
    trailing_parameter_comma_assert_method(
      source,
      "(value : Int32,) : Int32",
      ["value"], ["value : Int32"], ["Int32"] of String?, [nil] of String?, "Int32",
      receiver: true,
      body_binding_name: "value"
    )
  end

  it "admits one line feed after the final comma on an ordinary typed header" do
    source = "class Box\n  def f(value : Int32,\n  ) : Int32\n    value\n  end\nend\n"
    trailing_parameter_comma_assert_method(
      source,
      "(value : Int32,\n  ) : Int32",
      ["value"], ["value : Int32"], ["Int32"] of String?, [nil] of String?, "Int32",
      body_binding_name: "value"
    )
  end

  it "admits repeated line feeds after the final comma on an ordinary typed header" do
    source = "class Box\n  def f(value : Int32,\n\n  ) : Int32\n    value\n  end\nend\n"
    trailing_parameter_comma_assert_method(
      source,
      "(value : Int32,\n\n  ) : Int32",
      ["value"], ["value : Int32"], ["Int32"] of String?, [nil] of String?, "Int32",
      body_binding_name: "value"
    )
  end

  it "preserves the already-accepted top-level scalar trailing-comma route" do
    source = "def scalar(value : Int32,) : Int32\n  value\nend\n"
    result = trailing_parameter_comma_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.function_def?).should eq(1)
    tree.nodes.count(&.kind.method_def?).should eq(0)
    function = tree.nodes.find(&.kind.function_def?).not_nil!
    function.name.should eq("scalar")
    signature = tree.resolve(function.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
    signature.children.size.should eq(2)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::Parameter)
    parameter.name.should eq("value")
    trailing_parameter_comma_text(result, parameter.span).should eq("value : Int32")
  end

  it "preserves an empty receiver parameter list without a comma" do
    source = "class Box\n  def self.f() : Int32\n    1\n  end\nend\n"
    trailing_parameter_comma_assert_method(
      source,
      "() : Int32",
      [] of String, [] of String, [] of String?, [] of String?, "Int32",
      receiver: true
    )
  end
end
