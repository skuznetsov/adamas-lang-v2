require "../spec_helper"

private def multiline_typed_parameter_result(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multiline-typed-parameter", "mem://multiline-typed-parameter/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def multiline_typed_parameter_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def multiline_typed_parameter_assert_complete(
  source : String,
  method_name : String,
  signature_text : String,
  parameters : Array(NamedTuple(
    name: String,
    kind: AdamasV2::SyntaxNodeKind,
    source: String,
    restriction: String,
    default_source: String?)),
  result_type : String? = nil,
) : Nil
  result = multiline_typed_parameter_result(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

  tree = result.tree.not_nil!
  root = tree.resolve(tree.root)
  root.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
  root.children.size.should eq(2)
  tree.resolve(root.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  nominal_body = tree.resolve(root.children.last)
  nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
  nominal_body.children.size.should eq(1)
  method = tree.resolve(nominal_body.children.first)
  method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
  tree.nodes.count(&.kind.method_def?).should eq(1)
  method.name.should eq(method_name)
  method.children.size.should eq(2)

  signature = tree.resolve(method.children.first)
  signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
  tree.resolve(method.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  signature.span.validate_for!(result.revision)
  signature_start = source.index(signature_text).not_nil!.to_i64
  signature.span.start_byte.should eq(signature_start)
  signature.span.end_byte.should eq(signature_start + signature_text.bytesize)
  multiline_typed_parameter_text(result, signature.span).should eq(signature_text)
  signature.children.size.should eq(parameters.size + (result_type ? 1 : 0))

  parameters.each_with_index do |expected, index|
    parameter = tree.resolve(signature.children[index])
    parameter.kind.should eq(expected[:kind])
    parameter.name.should eq(expected[:name])
    parameter.span.validate_for!(result.revision)

    parameter_start = source.index(expected[:source]).not_nil!.to_i64
    parameter.span.start_byte.should eq(parameter_start)
    parameter.span.end_byte.should eq(parameter_start + expected[:source].bytesize)
    multiline_typed_parameter_text(result, parameter.span).should eq(expected[:source])

    expected_name_source = if expected[:kind] == AdamasV2::SyntaxNodeKind::InstanceVariableParameter
                             "@#{expected[:name]}"
                           else
                             expected[:name]
                           end
    name_span = parameter.name_span.not_nil!
    name_span.validate_for!(result.revision)
    name_start = parameter_start + expected[:source].index(expected_name_source).not_nil!.to_i64
    name_span.start_byte.should eq(name_start)
    name_span.end_byte.should eq(name_start + expected_name_source.bytesize)
    multiline_typed_parameter_text(result, name_span).should eq(expected_name_source)

    parameter.children.size.should eq(expected[:default_source] ? 2 : 1)
    restriction = tree.resolve(parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    restriction.span.validate_for!(result.revision)
    restriction_start = parameter_start + expected[:source].index(expected[:restriction]).not_nil!.to_i64
    restriction.span.start_byte.should eq(restriction_start)
    restriction.span.end_byte.should eq(restriction_start + expected[:restriction].bytesize)
    multiline_typed_parameter_text(result, restriction.span).should eq(expected[:restriction])

    if expected_default_source = expected[:default_source]
      default = tree.resolve(parameter.children.last)
      default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
      default.children.size.should eq(1)
      default.span.validate_for!(result.revision)
      default_start = parameter_start + expected[:source].index(expected_default_source).not_nil!.to_i64
      default.span.start_byte.should eq(default_start)
      default.span.end_byte.should eq(default_start + expected_default_source.bytesize)
      multiline_typed_parameter_text(result, default.span).should eq(expected_default_source)
    end
  end

  if expected_result_type = result_type
    result_node = tree.resolve(signature.children.last)
    result_node.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    result_node.span.validate_for!(result.revision)
    result_node.span.end_byte.should eq(signature.span.end_byte)
    result_node.span.start_byte.should eq(signature.span.end_byte - expected_result_type.bytesize)
    multiline_typed_parameter_text(result, result_node.span).should eq(expected_result_type)
  end
end

describe "multiline typed method parameters with defaults and instance variables" do
  it "admits defaults separated by a line feed between ordinary parameters" do
    # Pin row 7; source SHA-256 b340580b5b13d2737737aa79fa8cb79747c8eb70cfc74d3afff1dcfe4ebdf79c.
    multiline_typed_parameter_assert_complete(
      "class Box\n  def f(first : Int32 = 1,\n        second : Int32 = 2) : Int32\n    second\n  end\nend\n",
      "f",
      "(first : Int32 = 1,\n        second : Int32 = 2) : Int32",
      [
        {name: "first", kind: AdamasV2::SyntaxNodeKind::MethodParameter, source: "first : Int32 = 1", restriction: "Int32", default_source: "= 1"},
        {name: "second", kind: AdamasV2::SyntaxNodeKind::MethodParameter, source: "second : Int32 = 2", restriction: "Int32", default_source: "= 2"},
      ],
      "Int32"
    )
  end

  it "admits an instance-variable parameter with line feeds after the open and colon" do
    # Pin row 10; source SHA-256 f4cd7b2fe4578a627ff56077f73c2d2ce9be57adec2f092a9ca23fe42675db00.
    multiline_typed_parameter_assert_complete(
      "class Box\n  def initialize(\n    @count :\n      Int32\n  )\n  end\nend\n",
      "initialize",
      "(\n    @count :\n      Int32\n  )",
      [
        {name: "count", kind: AdamasV2::SyntaxNodeKind::InstanceVariableParameter, source: "@count :\n      Int32", restriction: "Int32", default_source: nil},
      ]
    )
  end

  it "admits multiple instance-variable parameters across a comma line feed" do
    # Pin row 11; source SHA-256 e8d6e5c2edb61e4893b8c01f84305611dff72f4144932b5d790bd157dbdc5173.
    multiline_typed_parameter_assert_complete(
      "class Box\n  def initialize(@left : Int32,\n                 @right : Int32\n  )\n  end\nend\n",
      "initialize",
      "(@left : Int32,\n                 @right : Int32\n  )",
      [
        {name: "left", kind: AdamasV2::SyntaxNodeKind::InstanceVariableParameter, source: "@left : Int32", restriction: "Int32", default_source: nil},
        {name: "right", kind: AdamasV2::SyntaxNodeKind::InstanceVariableParameter, source: "@right : Int32", restriction: "Int32", default_source: nil},
      ]
    )
  end

  it "preserves ordinary and instance-variable parameter order in a mixed list" do
    # Pin row 12; source SHA-256 d49e06bef57407ecb1bb9efc10f16f9b49f939c7a1d31c05880760f9753d998f.
    multiline_typed_parameter_assert_complete(
      "class Box\n  def initialize(name : String,\n                 @count : Int32,\n  )\n  end\nend\n",
      "initialize",
      "(name : String,\n                 @count : Int32,\n  )",
      [
        {name: "name", kind: AdamasV2::SyntaxNodeKind::MethodParameter, source: "name : String", restriction: "String", default_source: nil},
        {name: "count", kind: AdamasV2::SyntaxNodeKind::InstanceVariableParameter, source: "@count : Int32", restriction: "Int32", default_source: nil},
      ]
    )
  end

  it "admits an ordinary default with a line feed after the opening parenthesis" do
    # Pin row 27; source SHA-256 4ba11343cb9b8d32744d62863f480fad538aa489359136f72880506ebf909b80.
    multiline_typed_parameter_assert_complete(
      "class Box\n  def f(\n    value : Int32 = 1) : Int32\n    value\n  end\nend\n",
      "f",
      "(\n    value : Int32 = 1) : Int32",
      [
        {name: "value", kind: AdamasV2::SyntaxNodeKind::MethodParameter, source: "value : Int32 = 1", restriction: "Int32", default_source: "= 1"},
      ],
      "Int32"
    )
  end

  it "admits an ordinary default with a line feed after the type colon" do
    # Pin row 28; source SHA-256 985d23d7e9021e32449383abfcd28f08de2ee2a855771ba192fb4cdfe6a68c6b.
    multiline_typed_parameter_assert_complete(
      "class Box\n  def f(value :\n    Int32 = 1) : Int32\n    value\n  end\nend\n",
      "f",
      "(value :\n    Int32 = 1) : Int32",
      [
        {name: "value", kind: AdamasV2::SyntaxNodeKind::MethodParameter, source: "value :\n    Int32 = 1", restriction: "Int32", default_source: "= 1"},
      ],
      "Int32"
    )
  end

  it "admits an ordinary default followed by a line feed before the close" do
    # Pin row 29; source SHA-256 3f67bc5867a5ab0146c65f5e18bd0d7fb6a60d03e691b7413fad7457841e6c27.
    multiline_typed_parameter_assert_complete(
      "class Box\n  def f(value : Int32 = 1\n  ) : Int32\n    value\n  end\nend\n",
      "f",
      "(value : Int32 = 1\n  ) : Int32",
      [
        {name: "value", kind: AdamasV2::SyntaxNodeKind::MethodParameter, source: "value : Int32 = 1", restriction: "Int32", default_source: "= 1"},
      ],
      "Int32"
    )
  end

  it "admits multiple ordinary defaults and a final comma" do
    # Pin row 30; source SHA-256 5eef86ec7e2bf2e0ab3b4d656ed6ad10cd6bd95996846e9e59840ac6ea17d07b.
    multiline_typed_parameter_assert_complete(
      "class Box\n  def f(first : Int32 = 1,\n        second : Int32 = 2,\n  ) : Int32\n    second\n  end\nend\n",
      "f",
      "(first : Int32 = 1,\n        second : Int32 = 2,\n  ) : Int32",
      [
        {name: "first", kind: AdamasV2::SyntaxNodeKind::MethodParameter, source: "first : Int32 = 1", restriction: "Int32", default_source: "= 1"},
        {name: "second", kind: AdamasV2::SyntaxNodeKind::MethodParameter, source: "second : Int32 = 2", restriction: "Int32", default_source: "= 2"},
      ],
      "Int32"
    )
  end

  it "admits mixed ordinary and instance-variable defaults before a final comma" do
    # Pin row 31; source SHA-256 cb656fb6916fc31dec7806b35875471a068622fd2cf59a4f4b3cdb5ef73e6a70.
    multiline_typed_parameter_assert_complete(
      "class Box\n  def initialize(name : Int32 = 1,\n                 @count : Int32 = 2,\n  )\n  end\nend\n",
      "initialize",
      "(name : Int32 = 1,\n                 @count : Int32 = 2,\n  )",
      [
        {name: "name", kind: AdamasV2::SyntaxNodeKind::MethodParameter, source: "name : Int32 = 1", restriction: "Int32", default_source: "= 1"},
        {name: "count", kind: AdamasV2::SyntaxNodeKind::InstanceVariableParameter, source: "@count : Int32 = 2", restriction: "Int32", default_source: "= 2"},
      ]
    )
  end

  it "admits a multiline constructor header around an existing budget default" do
    # Pin row 32; source SHA-256 c2d2a8e4c49f99be0a9b4e3f34da80cfc75a021c9aff44153c50fb19a63e16b1.
    multiline_typed_parameter_assert_complete(
      "class ScalarFunctionLowering\n  def initialize(\n    @revision : SourceRevision,\n    @syntax_tree : SyntaxTree,\n    @budget : ScalarCompileBudget = ScalarCompileBudget.new,\n  )\n  end\nend\n",
      "initialize",
      "(\n    @revision : SourceRevision,\n    @syntax_tree : SyntaxTree,\n    @budget : ScalarCompileBudget = ScalarCompileBudget.new,\n  )",
      [
        {name: "revision", kind: AdamasV2::SyntaxNodeKind::InstanceVariableParameter, source: "@revision : SourceRevision", restriction: "SourceRevision", default_source: nil},
        {name: "syntax_tree", kind: AdamasV2::SyntaxNodeKind::InstanceVariableParameter, source: "@syntax_tree : SyntaxTree", restriction: "SyntaxTree", default_source: nil},
        {name: "budget", kind: AdamasV2::SyntaxNodeKind::InstanceVariableParameter, source: "@budget : ScalarCompileBudget = ScalarCompileBudget.new", restriction: "ScalarCompileBudget", default_source: "= ScalarCompileBudget.new"},
      ]
    )
  end

  it "admits a multiline module default through its direct nominal method route" do
    source = "module Box\n  def f(\n    value : Int32 = 1\n  ) : Int32\n    value\n  end\nend\n"
    result = multiline_typed_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::ModuleDef)
    root.children.size.should eq(2)
    tree.resolve(root.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    body = tree.resolve(root.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    body.children.size.should eq(1)
    method = tree.resolve(body.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.children.size.should eq(2)
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    multiline_typed_parameter_text(result, signature.span).should eq("(\n    value : Int32 = 1\n  ) : Int32")
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.children.size.should eq(2)
    default = tree.resolve(parameter.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    multiline_typed_parameter_text(result, default.span).should eq("= 1")
  end
end
