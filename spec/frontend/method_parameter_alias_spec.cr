require "../spec_helper"

private def method_parameter_alias_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-parameter-alias", "mem://method-parameter-alias/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def method_parameter_alias_assert_complete(
  source : String,
  label : String,
  method_name : String,
  parameter_kind : AdamasV2::SyntaxNodeKind,
  parameter_name : String,
  restriction_text : String,
  external_name : String,
  expected_formal_text : String,
) : AdamasV2::ParseResult
  result = method_parameter_alias_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  methods = tree.nodes.select { |node| node.kind.method_def? && node.name == method_name }
  methods.size.should eq(1)
  method = methods.first
  signature = tree.resolve(method.children.find { |ref| tree.resolve(ref).kind.method_signature? }.not_nil!)
  parameters = signature.children.compact_map do |ref|
    node = tree.resolve(ref)
    node if node.kind.method_parameter? || node.kind.instance_variable_parameter?
  end
  parameters.size.should eq(1)
  parameter = parameters.first
  parameter.kind.should eq(parameter_kind)
  parameter.name.should eq(parameter_name)
  internal_name_span = parameter.name_span.not_nil!
  internal_name_span.validate_for!(result.revision)
  expected_internal_text = parameter_kind.instance_variable_parameter? ? "@#{parameter_name}" : parameter_name
  String.new(result.revision.bytes[internal_name_span.start_byte.to_i...internal_name_span.end_byte.to_i]).should eq(expected_internal_text)
  metadata = parameter.external_parameter_name.not_nil!
  metadata.name.should eq(external_name)
  metadata.span.validate_for!(result.revision)
  formal_start = source.index(expected_formal_text).not_nil!.to_i64
  parameter.span.start_byte.should eq(formal_start)
  parameter.span.end_byte.should eq(formal_start + expected_formal_text.bytesize.to_i64)
  String.new(result.revision.bytes[parameter.span.start_byte.to_i...parameter.span.end_byte.to_i]).should eq(expected_formal_text)
  metadata.span.start_byte.should eq(formal_start)
  metadata.span.end_byte.should eq(formal_start + external_name.bytesize.to_i64)
  String.new(result.revision.bytes[metadata.span.start_byte.to_i...metadata.span.end_byte.to_i]).should eq(external_name)
  parameter.children.should_not be_empty
  restriction = tree.resolve(parameter.children.first)
  restriction.span.validate_for!(result.revision)
  String.new(result.revision.bytes[restriction.span.start_byte.to_i...restriction.span.end_byte.to_i]).should eq(restriction_text)
  result
end

private def method_parameter_alias_assert_no_tree(source : String, label : String) : AdamasV2::ParseResult
  result = method_parameter_alias_parse(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete)
  result.tree.should be_nil
  result.root.should be_nil
  result
end

private def method_parameter_alias_assert_unsupported(source : String, label : String) : AdamasV2::ParseResult
  result = method_parameter_alias_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  result.tree.should be_nil
  result.root.should be_nil
  result
end

describe "typed method parameter aliases" do
  it "accepts a receiver-free identifier alias before a bare star" do
    method_parameter_alias_assert_complete(
      "class C(T)\n  def copy(source value : T)\n  end\nend\n",
      "identifier-before-star",
      "copy",
      AdamasV2::SyntaxNodeKind::MethodParameter,
      "value",
      "T",
      "source",
      "source value : T"
    )
  end

  it "accepts a receiver-free identifier alias after a bare star" do
    method_parameter_alias_assert_complete(
      "class C(T)\n  def copy(*, source value : T)\n  end\nend\n",
      "identifier-after-star",
      "copy",
      AdamasV2::SyntaxNodeKind::MethodParameter,
      "value",
      "T",
      "source",
      "source value : T"
    )
  end

  it "accepts an instance-variable alias before a bare star" do
    method_parameter_alias_assert_complete(
      "class C(T)\n  def initialize(source @value : T)\n  end\nend\n",
      "ivar-before-star",
      "initialize",
      AdamasV2::SyntaxNodeKind::InstanceVariableParameter,
      "value",
      "T",
      "source",
      "source @value : T"
    )
  end

  it "accepts an instance-variable alias after a bare star" do
    method_parameter_alias_assert_complete(
      "class C(T)\n  def initialize(*, source @value : T)\n  end\nend\n",
      "ivar-after-star",
      "initialize",
      AdamasV2::SyntaxNodeKind::InstanceVariableParameter,
      "value",
      "T",
      "source",
      "source @value : T"
    )
  end

  it "accepts the measured generic Set constructor source" do
    source = "struct Set(T)\n  protected def initialize(*, using_hash @hash : Hash(T, Nil))\n  end\nend\n"
    method_parameter_alias_assert_complete(
      source,
      "set-generic-constructor",
      "initialize",
      AdamasV2::SyntaxNodeKind::InstanceVariableParameter,
      "hash",
      "Hash(T, Nil)",
      "using_hash",
      "using_hash @hash : Hash(T, Nil)"
    )
  end

  it "binds typed defaults and method bodies to the internal name only" do
    source = "class C\n  def copy(*, label local : Int32 = 1)\n    local\n    label\n  end\nend\n"
    result = method_parameter_alias_parse(source, "typed-default-binding")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "copy" }.not_nil!
    signature = tree.resolve(method.children.find { |ref| tree.resolve(ref).kind.method_signature? }.not_nil!)
    parameter = signature.children.compact_map do |ref|
      node = tree.resolve(ref)
      node if node.kind.method_parameter?
    end.first
    parameter.not_nil!.name.should eq("local")
    metadata = parameter.not_nil!.external_parameter_name.not_nil!
    metadata.name.should eq("label")
    metadata.span.validate_for!(result.revision)
    metadata.span.start_byte.should eq(parameter.not_nil!.span.start_byte)
    metadata.span.end_byte.should eq(metadata.span.start_byte + metadata.name.bytesize.to_i64)
    String.new(result.revision.bytes[metadata.span.start_byte.to_i...metadata.span.end_byte.to_i]).should eq("label")
    internal_name_span = parameter.not_nil!.name_span.not_nil!
    internal_name_span.validate_for!(result.revision)
    String.new(result.revision.bytes[internal_name_span.start_byte.to_i...internal_name_span.end_byte.to_i]).should eq("local")
    String.new(result.revision.bytes[parameter.not_nil!.span.start_byte.to_i...parameter.not_nil!.span.end_byte.to_i]).should eq(
      "label local : Int32 = 1"
    )
    parameter.not_nil!.children.size.should eq(2)
    tree.resolve(parameter.not_nil!.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    default = tree.resolve(parameter.not_nil!.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    default.children.size.should eq(1)
    default_value = tree.resolve(default.children.first)
    default_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    default_value.value.should eq("1")

    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    expressions = tree.resolve(body.children.first)
    expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    body_values = expressions.children.map { |ref| tree.resolve(ref) }
    body_values.size.should eq(2)
    body_values[0].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_values[0].name.should eq("local")
    body_values[1].kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    body_values[1].call_form.should eq(AdamasV2::CallForm::Implicit)
    body_values[1].name.should eq("label")
  end

  it "resolves a later alias default through the earlier internal name only" do
    source = "class C\n  def copy(*, label first : Int32, source second : Int32 = first)\n    second\n    source\n    label\n  end\nend\n"
    result = method_parameter_alias_parse(source, "prior-internal-default-binding")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "copy" }.not_nil!
    signature = tree.resolve(method.children.find { |ref| tree.resolve(ref).kind.method_signature? }.not_nil!)
    parameters = signature.children.compact_map do |ref|
      node = tree.resolve(ref)
      node if node.kind.method_parameter?
    end
    parameters.map(&.name.not_nil!).should eq(["first", "second"])
    parameters[0].external_parameter_name.not_nil!.name.should eq("label")
    parameters[1].external_parameter_name.not_nil!.name.should eq("source")
    parameters.each do |parameter|
      metadata = parameter.external_parameter_name.not_nil!
      metadata.span.validate_for!(result.revision)
      metadata.span.start_byte.should eq(parameter.span.start_byte)
      metadata.span.end_byte.should eq(metadata.span.start_byte + metadata.name.bytesize.to_i64)
      String.new(result.revision.bytes[metadata.span.start_byte.to_i...metadata.span.end_byte.to_i]).should eq(metadata.name)
      String.new(result.revision.bytes[parameter.span.start_byte.to_i...parameter.span.end_byte.to_i]).should start_with(metadata.name)
      parameter.name_span.not_nil!.validate_for!(result.revision)
    end
    default = tree.resolve(parameters[1].children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    default.children.size.should eq(1)
    default_value = tree.resolve(default.children.first)
    default_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    default_value.name.should eq("first")

    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    expressions = tree.resolve(body.children.first)
    expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    body_values = expressions.children.map { |ref| tree.resolve(ref) }
    body_values.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SyntaxNodeKind::Call,
    ])
    body_values.map(&.name).should eq(["second", "source", "label"])
  end

  it "preserves ordinary typed labels and direct instance-variable parameters" do
    source = "class C(T)\n  def copy(label : T, *, required : T)\n  end\nend\n"
    result = method_parameter_alias_parse(source, "ordinary-label-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "copy" }.not_nil!
    signature = tree.resolve(method.children.find { |ref| tree.resolve(ref).kind.method_signature? }.not_nil!)
    parameters = signature.children.compact_map do |ref|
      node = tree.resolve(ref)
      node if node.kind.method_parameter?
    end
    parameters.map(&.name.not_nil!).should eq(["label", "required"])
    parameters.each do |parameter|
      parameter.external_parameter_name.should be_nil
      tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    end
  end

  it "preserves direct typed instance-variable parameters" do
    source = "class C(T)\n  def initialize(*, @hash : Hash(T, Nil))\n  end\nend\n"
    result = method_parameter_alias_parse(source, "direct-ivar-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    parameter.name.should eq("hash")
    parameter.external_parameter_name.should be_nil
    tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
  end

  it "accepts collisions between external labels and other parameters' internal names" do
    source = "class C\n  def copy(label value : Int32, value other : Int32)\n  end\nend\n"
    result = method_parameter_alias_parse(source, "cross-role-name-collision")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameters = tree.nodes.select(&.kind.method_parameter?)
    parameters.map(&.name.not_nil!).should eq(["value", "other"])
    parameters.map { |parameter| parameter.external_parameter_name.not_nil!.name }.should eq(["label", "value"])
    parameters.each do |parameter|
      parameter.external_parameter_name.not_nil!.span.validate_for!(result.revision)
      parameter.name_span.not_nil!.validate_for!(result.revision)
    end
  end

  it "publishes no tree for an equal external and internal name" do
    method_parameter_alias_assert_no_tree(
      "class C(T)\n  def copy(same same : T)\n  end\nend\n",
      "equal-pair"
    )
  end

  it "publishes no tree for duplicate internal names" do
    method_parameter_alias_assert_no_tree(
      "class C(T)\n  def copy(first value : T, second value : T)\n  end\nend\n",
      "duplicate-internal"
    )
  end

  it "publishes no tree when an alias external label duplicates an ordinary implicit label" do
    method_parameter_alias_assert_no_tree(
      "class C(T)\n  def copy(first value : T, first : T)\n  end\nend\n",
      "duplicate-external-implicit-label"
    )
  end

  it "publishes no tree when an ordinary implicit label precedes the same alias external label" do
    method_parameter_alias_assert_no_tree(
      "class C(T)\n  def copy(first : T, first value : T)\n  end\nend\n",
      "duplicate-implicit-before-alias"
    )
  end

  it "publishes no tree for duplicate external labels across aliases" do
    method_parameter_alias_assert_no_tree(
      "class C(T)\n  def copy(first value : T, first other : T)\n  end\nend\n",
      "duplicate-alias-external"
    )
  end

  it "publishes no tree for a three-name parameter" do
    method_parameter_alias_assert_no_tree(
      "class C(T)\n  def copy(first middle last : T)\n  end\nend\n",
      "three-name-parameter"
    )
  end

  it "keeps root typed aliases outside this syntax slice" do
    method_parameter_alias_assert_unsupported(
      "def root_alias(source value : Int32)\nend\n",
      "root-typed-alias"
    )
  end

  it "accepts a source-owned typed alias under a self receiver" do
    method_parameter_alias_assert_complete(
      "class C(T)\n  def self.build(source value : T)\n  end\nend\n",
      "self-receiver-typed-alias",
      "build",
      AdamasV2::SyntaxNodeKind::MethodParameter,
      "value",
      "T",
      "source",
      "source value : T"
    )
  end

  it "keeps untyped identifier aliases outside this syntax slice" do
    method_parameter_alias_assert_unsupported(
      "class C\n  def copy(*, source value)\n  end\nend\n",
      "untyped-identifier-alias"
    )
  end

  it "keeps untyped identifier aliases before a bare star outside this syntax slice" do
    method_parameter_alias_assert_unsupported(
      "class C\n  def copy(source value, *)\n  end\nend\n",
      "untyped-identifier-alias-before-star"
    )
  end

  it "keeps untyped instance-variable aliases outside this syntax slice" do
    method_parameter_alias_assert_unsupported(
      "class C\n  def initialize(*, source @value)\n  end\nend\n",
      "untyped-ivar-alias"
    )
  end

  it "keeps untyped instance-variable aliases before a bare star outside this syntax slice" do
    method_parameter_alias_assert_unsupported(
      "class C\n  def initialize(source @value, *)\n  end\nend\n",
      "untyped-ivar-alias-before-star"
    )
  end

  it "keeps quoted external aliases outside this syntax slice" do
    method_parameter_alias_assert_unsupported(
      "class C(T)\n  def initialize(*, \"using-hash\" @hash : Hash(T, Nil))\n  end\nend\n",
      "quoted-external-alias"
    )
  end

  it "rejects the source-confirmed missing gap before a typed alias restriction" do
    result = method_parameter_alias_parse(
      "class C\n  def copy(label value: Int32)\n  end\nend\n",
      "alias-missing-gap-before-colon"
    )
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
  end
end
