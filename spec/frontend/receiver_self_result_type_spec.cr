require "../spec_helper"

private def receiver_self_result_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-self-result", "mem://receiver-self-result/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_self_result_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def receiver_self_result_assert_signature(
  result : AdamasV2::ParseResult,
  method_name : String,
  signature_text : String,
  parameters : Array(Tuple(String, String)),
) : AdamasV2::SyntaxTree
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  source = String.new(result.revision.bytes)
  tree.nodes.count(&.kind.method_def?).should eq(1)

  method = tree.nodes.find { |node| node.kind.method_def? && node.name == method_name }.not_nil!
  method.children.size.should eq(3)
  receiver = tree.resolve(method.children.first)
  receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
  receiver_start = source.index("self.#{method_name}").not_nil!.to_i64
  receiver.span.start_byte.should eq(receiver_start)
  receiver.span.end_byte.should eq(receiver_start + "self".bytesize)
  receiver.span.validate_for!(result.revision)
  receiver_self_result_text(tree, receiver.span).should eq("self")

  signature = tree.resolve(method.children[1])
  signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
  signature_start = source.index(signature_text).not_nil!.to_i64
  signature.span.start_byte.should eq(signature_start)
  signature.span.end_byte.should eq(signature_start + signature_text.bytesize)
  signature.span.validate_for!(result.revision)
  receiver_self_result_text(tree, signature.span).should eq(signature_text)
  signature.children.size.should eq(parameters.size + 1)

  parameters.each_with_index do |(name, restriction_text), index|
    parameter = tree.resolve(signature.children[index])
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq(name)
    parameter.children.size.should eq(1)
    parameter_text = "#{name} : #{restriction_text}"
    parameter_start = source.index(parameter_text).not_nil!.to_i64
    parameter.span.start_byte.should eq(parameter_start)
    parameter.span.end_byte.should eq(parameter_start + parameter_text.bytesize)
    receiver_self_result_text(tree, parameter.span).should eq(parameter_text)

    name_span = parameter.name_span.not_nil!
    name_span.start_byte.should eq(parameter_start)
    name_span.end_byte.should eq(parameter_start + name.bytesize)
    receiver_self_result_text(tree, name_span).should eq(name)

    restriction = tree.resolve(parameter.children.first)
    case restriction_text
    when "self"
      restriction.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    when "Array(self)"
      restriction.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
      tree.resolve(restriction.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      tree.resolve(restriction.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    else
      restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    end
    restriction_start = parameter_start + name.bytesize + 3
    restriction.span.start_byte.should eq(restriction_start)
    restriction.span.end_byte.should eq(restriction_start + restriction_text.bytesize)
    receiver_self_result_text(tree, restriction.span).should eq(restriction_text)
  end

  result_type = tree.resolve(signature.children.last)
  expected_result = signature_text.split(": ").last
  result_type_text = expected_result.not_nil!
  case result_type_text
  when "self"
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    result_type.value.should eq("self")
    result_type.children.should be_empty
  when "Array(self)"
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(result_type.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(result_type.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
  else
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end
  result_start = signature_start + signature_text.bytesize - result_type_text.bytesize
  result_type.span.start_byte.should eq(result_start)
  result_type.span.end_byte.should eq(result_start + result_type_text.bytesize)
  result_type.span.validate_for!(result.revision)
  receiver_self_result_text(tree, result_type.span).should eq(result_type_text)

  body = tree.resolve(method.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  owner_member_ref = tree.nodes.find do |node|
    node.kind.visibility_modifier? && node.children == [method.ref]
  end.try(&.ref) || method.ref
  owner_body = tree.nodes.find do |node|
    node.kind.nominal_body? && node.children.includes?(owner_member_ref)
  end.not_nil!
  owner = tree.nodes.find do |node|
    node.kind.class_def? && node.children.last? == owner_body.ref
  end.not_nil!
  owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
  tree
end

private def receiver_self_result_rebuild(
  tree : AdamasV2::SyntaxTree,
  child_overrides : Hash(Int32, Array(AdamasV2::NodeRef)),
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(tree.revision, "receiver-self-result-forgery")
  refs = Array(AdamasV2::NodeRef?).new(tree.nodes.size, nil)
  nodes = [] of AdamasV2::SyntaxNode

  tree.nodes.each_with_index do |node, old_index|
    children = child_overrides[old_index]? || node.children
    mapped_children = children.map { |child| refs[child.index.to_i32].not_nil! }
    new_ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(
      new_ref,
      node.kind,
      node.span,
      node.name,
      node.value,
      mapped_children,
      node.call_form,
      node.name_span,
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span,
      node.integer_literal
    )
    refs[old_index] = new_ref
  end

  root = refs[tree.root.index.to_i32].not_nil!
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

describe "receiver-qualified Self result with parameters" do
  it "admits a direct typed-parameter Self result with exact syntax ownership and spans" do
    source = "class Box\n  def self.build(value : Int32) : self\n    nil\n  end\nend\n"
    result = receiver_self_result_parse(source, "direct-one")
    tree = receiver_self_result_assert_signature(
      result,
      "build",
      "(value : Int32) : self",
      [{"value", "Int32"}]
    )
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    signature = tree.resolve(method.children[1])
    tree.resolve(signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
  end

  it "admits the four typed LexScan token parameters and preserves each result link" do
    source = "class LexScanContext\n  def self.token(kind : LexTokenKind, value : String, start_byte : Int32, finish_byte : Int32) : self\n    nil\n  end\nend\n"
    result = receiver_self_result_parse(source, "lex-scan-four")
    tree = receiver_self_result_assert_signature(
      result,
      "token",
      "(kind : LexTokenKind, value : String, start_byte : Int32, finish_byte : Int32) : self",
      [{"kind", "LexTokenKind"}, {"value", "String"}, {"start_byte", "Int32"}, {"finish_byte", "Int32"}]
    )
    signature = tree.resolve(tree.nodes.find(&.kind.method_def?).not_nil!.children[1])
    signature.children.size.should eq(5)
    signature.children.first(4).each_with_index do |parameter_ref, index|
      parameter = tree.resolve(parameter_ref)
      parameter.name.should eq(["kind", "value", "start_byte", "finish_byte"][index])
    end
    tree.resolve(signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
  end

  it "preserves visibility wrappers around receiver Self results for private and protected methods" do
    [
      {"private", AdamasV2::DeclarationVisibility::Private},
      {"protected", AdamasV2::DeclarationVisibility::Protected},
    ].each do |modifier, visibility|
      source = "class Box\n  #{modifier} def self.build(value : Int32) : self\n    nil\n  end\nend\n"
      result = receiver_self_result_parse(source, "#{modifier}-wrapper")
      tree = receiver_self_result_assert_signature(
        result,
        "build",
        "(value : Int32) : self",
        [{"value", "Int32"}]
      )
      method = tree.nodes.find(&.kind.method_def?).not_nil!
      method.visibility.should be_nil
      wrapper = tree.nodes.find do |node|
        node.kind.visibility_modifier? && node.children == [method.ref]
      end.not_nil!
      wrapper.visibility.should eq(visibility)
      modifier_start = source.index(modifier).not_nil!.to_i64
      wrapper.span.start_byte.should eq(modifier_start)
      receiver_self_result_text(tree, wrapper.span).should start_with(modifier)
      body = tree.nodes.find do |node|
        node.kind.nominal_body? && node.children.includes?(wrapper.ref)
      end.not_nil!
      tree.nodes.any? do |node|
        node.kind.class_def? && node.children.last? == body.ref
      end.should be_true
    end
  end

  it "keeps the receiver zero-parameter Self result control" do
    source = "class Box\n  def self.build() : self\n    nil\n  end\nend\n"
    tree = receiver_self_result_assert_signature(
      receiver_self_result_parse(source, "zero-parameter-control"),
      "build",
      "() : self",
      [] of Tuple(String, String)
    )
    tree.nodes.count(&.kind.self_type?).should eq(1)
  end

  it "admits source-owned defaults and untyped parameters with a Self result" do
    cases = [
      {"default", "class Box\n  def self.build(value : Int32 = 1) : self\n    nil\n  end\nend\n", true},
      {"untyped", "class Box\n  def self.build(value) : self\n    nil\n  end\nend\n", false},
    ]

    cases.each do |label, source, has_default|
      result = receiver_self_result_parse(source, "admitted-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "build" }.not_nil!
      tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
      signature = tree.resolve(method.children[1])
      signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
      parameter = tree.resolve(signature.children.first)
      parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
      parameter.name.should eq("value")
      if has_default
        parameter.children.size.should eq(2)
        default = tree.resolve(parameter.children.last)
        default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
        receiver_self_result_text(tree, default.span).should eq("= 1")
        tree.resolve(default.children.first).value.should eq("1")
      else
        parameter.children.should be_empty
      end
      tree.resolve(signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    end
  end

  it "admits Self as a direct or nested receiver-method parameter and result type" do
    admitted = [
      {"direct-parameter", "class Box\n  def self.build(value : self) : self\n    nil\n  end\nend\n", "(value : self) : self", [{"value", "self"}], "self"},
      {"nested-parameter", "class Box\n  def self.build(value : Array(self)) : self\n    nil\n  end\nend\n", "(value : Array(self)) : self", [{"value", "Array(self)"}], "self"},
      {"nested-result", "class Box\n  def self.build(value : Int32) : Array(self)\n    nil\n  end\nend\n", "(value : Int32) : Array(self)", [{"value", "Int32"}], "Array(self)"},
    ] of Tuple(String, String, String, Array(Tuple(String, String)), String)

    admitted.each do |label, source, signature_text, parameters, result_type|
      tree = receiver_self_result_assert_signature(
        receiver_self_result_parse(source, label), "build", signature_text, parameters
      )
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "build" }.not_nil!
      signature = tree.resolve(method.children[1])
      result = tree.resolve(signature.children.last)
      expected_kind = result_type == "self" ? AdamasV2::SyntaxNodeKind::SelfType : AdamasV2::SyntaxNodeKind::GenericType
      result.kind.should eq(expected_kind)
      receiver_self_result_text(tree, result.span).should eq(result_type)
    end

    source = "class Box\n  def self.build(@value : Int32) : self\n    nil\n  end\nend\n"
    result = receiver_self_result_parse(source, "instance-variable")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "rejects a Self result reordered before its parameter by source-span validation" do
    source = "class Box\n  def self.build(value : Int32) : self\n    nil\n  end\nend\n"
    result = receiver_self_result_parse(source, "nonfinal-forgery")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    signature = tree.resolve(method.children[1])
    overrides = Hash(Int32, Array(AdamasV2::NodeRef)).new
    overrides[signature.ref.index.to_i32] = [signature.children.last, signature.children.first]

    error = expect_raises(ArgumentError) do
      receiver_self_result_rebuild(tree, overrides)
    end
    error.message.should eq("syntax child spans must be ordered and non-overlapping")
  end
end
