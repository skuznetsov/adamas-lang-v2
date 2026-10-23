require "../spec_helper"

private def enum_method_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("enum-method-spec", "mem://enum-method/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def enum_method_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def enum_method_body(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  enum_node = tree.nodes.find(&.kind.enum_def?).not_nil!
  body_ref = enum_node.children.last
  body = tree.resolve(body_ref)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
  body.ref.should eq(body_ref)
  tree.nodes.count { |node| node.children.includes?(body_ref) }.should eq(1)
  body
end

private def enum_method_assert_method_shape(
  result : AdamasV2::ParseResult,
  method : AdamasV2::SyntaxNode,
  expected_name : String,
) : Nil
  tree = result.tree.not_nil!
  method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
  method.name.should eq(expected_name)
  method.children.size.should eq(2)
  signature = tree.resolve(method.children[0])
  signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
  body = tree.resolve(method.children[1])
  body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  method.end_span.should_not be_nil
  method.end_span.not_nil!.validate_for!(result.revision)
  enum_method_text(result, method.end_span.not_nil!).should eq("end")
  method.span.validate_for!(result.revision)
end

describe "enum method-body grammar" do
  it "keeps multiple direct receiver-free methods under one ordered EnumBody" do
    source = "enum EmptyMethods\n  def first\n    1\n  end\n  def second\n    2\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    body = enum_method_body(tree)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
    body.children.size.should eq(2)
    methods = body.children.map { |ref| tree.resolve(ref) }
    methods.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::MethodDef, AdamasV2::SyntaxNodeKind::MethodDef])
    methods.each_with_index do |method, index|
      enum_method_assert_method_shape(result, method, index == 0 ? "first" : "second")
    end
    enum_method_text(result, methods[0].span).should eq("def first\n    1\n  end")
    enum_method_text(result, methods[1].span).should eq("def second\n    2\n  end")
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "preserves interleaved method and member order" do
    source = "enum Interleaved\n  def first\n    1\n  end\n  Ready\n  def second\n    2\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    enum_node = tree.resolve(tree.root)
    enum_node.kind.should eq(AdamasV2::SyntaxNodeKind::EnumDef)
    body = enum_method_body(tree)
    enum_node.children.last.should eq(body.ref)
    children = body.children.map { |ref| tree.resolve(ref) }
    children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::MethodDef,
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::MethodDef,
    ])
    children[0].name.should eq("first")
    children[1].name.should eq("Ready")
    children[2].name.should eq("second")
    enum_method_assert_method_shape(result, children[0], "first")
    enum_method_assert_method_shape(result, children[2], "second")
    enum_method_text(result, children[0].span).should eq("def first\n    1\n  end")
    enum_method_text(result, children[2].span).should eq("def second\n    2\n  end")
    children.each do |child|
      tree.nodes.count { |node| node.children.includes?(child.ref) }.should eq(1)
      child.span.validate_for!(result.revision)
    end
  end

  it "admits the shared SelfType result and parameter headers" do
    result_source = "enum SelfResult\n  def duplicate : self\n    1\n  end\nend\n"
    result = enum_method_parse(result_source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    result_tree = result.tree.not_nil!
    result_method = result_tree.resolve(enum_method_body(result_tree).children.first)
    enum_method_assert_method_shape(result, result_method, "duplicate")
    result_signature = result_tree.resolve(result_method.children.first)
    result_signature.children.size.should eq(1)
    result_type = result_tree.resolve(result_signature.children.first)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    enum_method_text(result, result_type.span).should eq("self")

    parameter_source = "enum SelfParameter\n  def accept(value : self)\n    value\n  end\nend\n"
    parameter_result = enum_method_parse(parameter_source)
    parameter_result.status.should eq(AdamasV2::ParseStatus::Complete), parameter_result.issue.try(&.message)
    parameter_result.issue.should be_nil
    parameter_tree = parameter_result.tree.not_nil!
    parameter_method = parameter_tree.resolve(enum_method_body(parameter_tree).children.first)
    enum_method_assert_method_shape(parameter_result, parameter_method, "accept")
    parameter_signature = parameter_tree.resolve(parameter_method.children.first)
    parameter_signature.children.size.should eq(1)
    parameter = parameter_tree.resolve(parameter_signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    restriction = parameter_tree.resolve(parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    enum_method_text(parameter_result, restriction.span).should eq("self")
  end

  it "preserves an external method-parameter name inside the enum method owner" do
    source = "enum ExternalParameter\n  def accept(external value : Int32)\n    value\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    method = tree.resolve(enum_method_body(tree).children.first)
    enum_method_assert_method_shape(result, method, "accept")
    signature = tree.resolve(method.children.first)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    external_name = parameter.external_parameter_name.not_nil!
    external_name.name.should eq("external")
    external_name.span.validate_for!(result.revision)
    enum_method_text(result, external_name.span).should eq("external")
  end

  it "keeps NominalBody and EnumBody paired with their matching owners" do
    source = "class WrongOwner\n  def work\n    1\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.nominal_body?).not_nil!
    forged_body = AdamasV2::SyntaxNode.new(
      body.ref,
      AdamasV2::SyntaxNodeKind::EnumBody,
      body.span,
      nil,
      nil,
      body.children
    )
    forged_nodes = tree.nodes.map { |node| node.ref == body.ref ? forged_body : node }

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(result.revision, tree.arena_id, tree.root, forged_nodes)
    end

    enum_source = "enum WrongOwner\n  def work\n    1\n  end\nend\n"
    enum_result = enum_method_parse(enum_source)
    enum_result.status.should eq(AdamasV2::ParseStatus::Complete), enum_result.issue.try(&.message)
    enum_tree = enum_result.tree.not_nil!
    enum_body = enum_tree.nodes.find(&.kind.enum_body?).not_nil!
    forged_nominal_body = AdamasV2::SyntaxNode.new(
      enum_body.ref,
      AdamasV2::SyntaxNodeKind::NominalBody,
      enum_body.span,
      nil,
      nil,
      enum_body.children
    )
    forged_enum_nodes = enum_tree.nodes.map { |node| node.ref == enum_body.ref ? forged_nominal_body : node }

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(enum_result.revision, enum_tree.arena_id, enum_tree.root, forged_enum_nodes)
    end
  end

  it "preserves enum member and method source order when the two captured helpers coexist" do
    source = "enum SyntaxNodeKind\n  Return\n  Break\n  Next\n\n  def control_transfer? : Bool\n    in?(SyntaxNodeKind::Return, SyntaxNodeKind::Break, SyntaxNodeKind::Next)\n  end\n\n  def control_transfer_keyword : String?\n    return \"return\" if return?\n    return \"break\" if break?\n    return \"next\" if next?\n    nil\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    body = enum_method_body(tree)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::EnumBody)
    body_children = body.children.map { |ref| tree.resolve(ref) }
    body_children.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::EnumMember,
      AdamasV2::SyntaxNodeKind::MethodDef,
      AdamasV2::SyntaxNodeKind::MethodDef,
    ])
    body_children.first(3).map(&.name).should eq(["Return", "Break", "Next"])
    methods = body_children.select(&.kind.method_def?)
    methods.map(&.name).should eq(["control_transfer?", "control_transfer_keyword"])
    methods.each_with_index do |method, index|
      enum_method_assert_method_shape(result, method, index == 0 ? "control_transfer?" : "control_transfer_keyword")
      parent_occurrences = tree.nodes.count { |candidate| candidate.children.includes?(method.ref) }
      parent_occurrences.should eq(1)
    end
    tree.nodes.count(&.kind.return?).should eq(3)
    tree.nodes.each { |node| node.span.validate_for!(result.revision) }
  end

  it "keeps an explicit receiver method tree-free at the enum owner boundary" do
    source = "enum ReceiverMethod\n  def self.build(value : Int32) : ReceiverMethod\n    value\n  end\nend\n"
    result = enum_method_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "preserves the current assigned-member refusal" do
    result = enum_method_parse("enum AssignedMember\n  Ready = 1\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "does not publish a tree for malformed method or enclosing enum boundaries" do
    sources = [
      "enum MalformedHeader\n  def broken(value : Int32\n    value\n  end\nend\n",
      "enum MissingEnd\n  def value\n    1\n  end\n",
    ]
    sources.each do |source|
      result = enum_method_parse(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), source
      result.tree.should be_nil, source
      result.root.should be_nil, source
    end
  end
end
