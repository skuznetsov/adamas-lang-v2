require "../spec_helper"
require "json"
require "digest/sha256"

private def visibility_receiver_method_rows : Array(JSON::Any)
  JSON.parse(File.read("spec/frontend/fixtures/visibility_receiver_method_cases.json"))["cases"].as_a
end

private def visibility_receiver_method_row(id : String) : JSON::Any
  visibility_receiver_method_rows.find { |row| row["id"].as_s == id }.not_nil!
end

private def visibility_receiver_method_source(id : String) : String
  row = visibility_receiver_method_row(id)
  source = row["source"].as_s
  source.bytesize.should eq(row["source_bytes"].as_i), id
  Digest::SHA256.hexdigest(source).should eq(row["source_sha256"].as_s), id
  source
end

private def visibility_receiver_method_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("visibility-receiver-method", "mem://visibility-receiver-method/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def visibility_receiver_method_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def visibility_receiver_method_nodes(tree : AdamasV2::SyntaxTree) : Array(AdamasV2::SyntaxNode)
  tree.nodes.select(&.kind.method_def?)
end

private def visibility_receiver_method_parent_indices(tree : AdamasV2::SyntaxTree) : Array(Int32)
  parents = Array(Int32).new(tree.nodes.size, -1)
  tree.nodes.each_with_index do |parent, parent_index|
    parent.children.each { |child| parents[child.index.to_i32] = parent_index.to_i32 }
  end
  parents
end

private def visibility_receiver_method_assert_wrapped(
  tree : AdamasV2::SyntaxTree,
  source : String,
  method_name : String,
  modifier : AdamasV2::DeclarationVisibility,
  owner_kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  method = visibility_receiver_method_nodes(tree).find { |node| node.name == method_name }.not_nil!
  method.children.size.should eq(3)
  receiver = tree.resolve(method.children.first)
  receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
  visibility_receiver_method_text(tree, receiver.span).should eq("self")

  signature = tree.resolve(method.children[1])
  signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
  method_body = tree.resolve(method.children[2])
  method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)

  wrapper = tree.nodes.find do |node|
    node.kind.visibility_modifier? && node.children == [method.ref]
  end.not_nil!
  wrapper.visibility.should eq(modifier)

  parents = visibility_receiver_method_parent_indices(tree)
  body_index = parents[wrapper.ref.index.to_i32]
  body_index.should be >= 0
  body = tree.nodes[body_index]
  body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
  body.children.should contain(wrapper.ref)
  owner_index = parents[body_index]
  owner_index.should be >= 0
  owner = tree.nodes[owner_index]
  owner.kind.should eq(owner_kind)
  owner.children.last.should eq(body.ref)

  visibility_start = source.index(modifier.private? ? "private" : "protected").not_nil!.to_i64
  wrapper.span.start_byte.should eq(visibility_start)
  visibility_end = source.index("def self.#{method_name}").not_nil!.to_i64 + "def self.#{method_name}".bytesize
  method.name_span.should_not be_nil
  name_span = method.name_span.not_nil!
  visibility_receiver_method_text(tree, name_span).should eq(method_name)
  name_span.start_byte.should eq(source.index(method_name).not_nil!.to_i64)
  method.span.start_byte.should eq(source.index("def self.#{method_name}").not_nil!.to_i64)
  method.span.end_byte.should be > visibility_end
  visibility_receiver_method_text(tree, wrapper.span).should start_with(modifier.private? ? "private" : "protected")
  method
end

private def visibility_receiver_method_assert_classvar_opassign!(
  tree : AdamasV2::SyntaxTree,
  source : String,
  operator : String,
  expected_parent : AdamasV2::SyntaxNodeKind,
  expected_call_blocks : Int32,
) : AdamasV2::SyntaxNode
  writes = tree.nodes.select(&.kind.op_assign?)
  writes.size.should eq(1)
  write = writes.first
  write.name.should eq(operator)
  write.children.size.should eq(2)

  target = tree.resolve(write.children.first)
  target.kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
  target.name.should eq("@@count")
  value = tree.resolve(write.children.last)
  value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  visibility_receiver_method_text(tree, value.span).should eq("1")
  value.integer_literal.not_nil!.kind.should eq(AdamasV2::IntegerLiteralKind::Decimal)

  operator_span = write.name_span.not_nil!
  operator_text = "#{operator}="
  visibility_receiver_method_text(tree, operator_span).should eq(operator_text)
  operator_start = source.index(operator_text).not_nil!.to_i64
  operator_span.start_byte.should eq(operator_start)
  operator_span.end_byte.should eq(operator_start + operator_text.bytesize)
  visibility_receiver_method_text(tree, write.span).should eq("@@count #{operator_text} 1")

  parent = tree.nodes.find { |node| node.children.includes?(write.ref) }.not_nil!
  parent.kind.should eq(expected_parent)
  tree.nodes.count(&.kind.call_with_block?).should eq(expected_call_blocks)
  write
end

describe "visibility-wrapped direct self methods" do
  it "uses the byte-identical measured 24-row pin corpus" do
    corpus = File.read("spec/frontend/fixtures/visibility_receiver_method_cases.json")
    Digest::SHA256.hexdigest(corpus).should eq("2922308fe8a5ce112c698dded553fdb59a96bc3620c42ed6640dbd0530e78646")
    input = JSON.parse(corpus)
    input["case_count"].as_i.should eq(24)
    rows = input["cases"].as_a
    rows.size.should eq(24)
    rows.sum { |row| row["source"].as_s.bytesize }.should eq(4_101)
  end

  it "admits and preserves the exact ClassDef receiver-method shape" do
    source = visibility_receiver_method_source("private_class_self_typed_parameter")
    result = visibility_receiver_method_parse(source, "private-class-typed")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = visibility_receiver_method_assert_wrapped(
      tree, source, "fetch", AdamasV2::DeclarationVisibility::Private, AdamasV2::SyntaxNodeKind::ClassDef
    )
    signature = tree.resolve(method.children[1])
    signature.children.size.should eq(2)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    visibility_receiver_method_text(tree, result_type.span).should eq("Int32")
  end

  it "admits an empty parenthesized signature under protected visibility" do
    source = visibility_receiver_method_source("protected_class_self_empty_parentheses")
    result = visibility_receiver_method_parse(source, "protected-class-empty")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = visibility_receiver_method_assert_wrapped(
      tree, source, "version", AdamasV2::DeclarationVisibility::Protected, AdamasV2::SyntaxNodeKind::ClassDef
    )
    signature = tree.resolve(method.children[1])
    signature.children.size.should eq(1)
    visibility_receiver_method_text(tree, signature.span).should eq("() : Int32")
  end

  it "admits a receiver method without parameters under private module visibility" do
    source = visibility_receiver_method_source("private_module_self_no_parameters")
    result = visibility_receiver_method_parse(source, "private-module-no-parameters")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = visibility_receiver_method_assert_wrapped(
      tree, source, "key", AdamasV2::DeclarationVisibility::Private, AdamasV2::SyntaxNodeKind::ModuleDef
    )
    signature = tree.resolve(method.children[1])
    signature.children.size.should eq(1)
    tree.resolve(signature.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "admits parenthesized multiline parameters under protected module visibility" do
    source = visibility_receiver_method_source("protected_module_self_multiline_parameter")
    result = visibility_receiver_method_parse(source, "protected-module-multiline-parameter")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = visibility_receiver_method_assert_wrapped(
      tree, source, "lookup", AdamasV2::DeclarationVisibility::Protected, AdamasV2::SyntaxNodeKind::ModuleDef
    )
    signature = tree.resolve(method.children[1])
    signature.children.size.should eq(2)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("key")
    visibility_receiver_method_text(tree, signature.span).should eq("(\n    key : String\n  ) : String")
  end

  it "admits a Self result under private visibility without widening body expressions" do
    source = visibility_receiver_method_source("private_class_self_result")
    result = visibility_receiver_method_parse(source, "private-class-self-result")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = visibility_receiver_method_assert_wrapped(
      tree, source, "factory", AdamasV2::DeclarationVisibility::Private, AdamasV2::SyntaxNodeKind::ClassDef
    )
    signature = tree.resolve(method.children[1])
    tree.resolve(signature.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    tree.resolve(method.children.last).children.should be_empty
  end

  it "admits a nested module receiver method under protected visibility" do
    source = visibility_receiver_method_source("protected_nested_module_self_method")
    result = visibility_receiver_method_parse(source, "nested-protected-module")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    inner = tree.nodes.find do |node|
      next false unless node.kind.module_def?

      name_path = tree.resolve(node.children.first)
      name_path.kind.path? && name_path.children.any? { |segment| tree.resolve(segment).name == "Inner" }
    end.not_nil!
    body = tree.resolve(inner.children.last)
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "ready" }.not_nil!
    visibility_receiver_method_assert_wrapped(
      tree, source, "ready", AdamasV2::DeclarationVisibility::Protected, AdamasV2::SyntaxNodeKind::ModuleDef
    )
    wrapper = tree.nodes.find { |node| node.kind.visibility_modifier? && node.children == [method.ref] }.not_nil!
    body.children.should contain(wrapper.ref)
  end

  it "preserves ordinary visible and direct receiver methods without wrapper changes" do
    {
      {visibility_receiver_method_source("private_class_plain_method_control"), "fetch", AdamasV2::SyntaxNodeKind::ClassDef, false, true},
      {visibility_receiver_method_source("direct_class_self_method_control"), "fetch", AdamasV2::SyntaxNodeKind::ClassDef, true, false},
      {visibility_receiver_method_source("direct_module_self_method_control"), "ready", AdamasV2::SyntaxNodeKind::ModuleDef, true, false},
    }.each_with_index do |(source, method_name, owner_kind, expected_receiver, expected_wrapper), index|
      result = visibility_receiver_method_parse(source, "preservation-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      owner = tree.resolve(tree.root)
      owner.kind.should eq(owner_kind)
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == method_name }.not_nil!
      receiver_bearing = tree.resolve(method.children.first).kind.method_self_receiver?
      wrapper = tree.nodes.any? { |node| node.kind.visibility_modifier? && node.children.includes?(method.ref) }
      wrapper.should eq(expected_wrapper)
      receiver_bearing.should eq(expected_receiver)
    end
  end

  it "admits the two receiver-free multiline visibility signatures" do
    {
      {
        visibility_receiver_method_source("private_unqualified_multiline_default_guard"),
        "fetch",
        AdamasV2::DeclarationVisibility::Private,
        [AdamasV2::SyntaxNodeKind::MethodParameter, AdamasV2::SyntaxNodeKind::MethodParameter, AdamasV2::SyntaxNodeKind::Path],
      },
      {
        visibility_receiver_method_source("protected_unqualified_multiline_ivar_guard"),
        "initialize",
        AdamasV2::DeclarationVisibility::Protected,
        [AdamasV2::SyntaxNodeKind::InstanceVariableParameter, AdamasV2::SyntaxNodeKind::InstanceVariableParameter],
      },
    }.each_with_index do |(source, method_name, visibility, expected_signature_kinds), index|
      result = visibility_receiver_method_parse(source, "receiver-free-multiline-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      methods = visibility_receiver_method_nodes(tree)
      methods.size.should eq(1)
      method = methods.first
      method.name.should eq(method_name)
      method.children.size.should eq(2)
      signature = tree.resolve(method.children.first)
      signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
      signature.children.map { |ref| tree.resolve(ref).kind }.should eq(expected_signature_kinds)
      if method_name == "fetch"
        result_type = tree.resolve(signature.children.last)
        result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
        visibility_receiver_method_text(tree, result_type.span).should eq("Int32")
      end
      tree.resolve(method.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)

      wrapper = tree.nodes.find { |node| node.kind.visibility_modifier? && node.children == [method.ref] }.not_nil!
      wrapper.visibility.should eq(visibility)
      parents = visibility_receiver_method_parent_indices(tree)
      body_index = parents[wrapper.ref.index.to_i32]
      body_index.should be >= 0
      body = tree.nodes[body_index]
      body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
      owner_index = parents[body_index]
      owner_index.should be >= 0
      owner = tree.nodes[owner_index]
      owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
      owner.children.last.should eq(body.ref)
    end
  end

  it "admits a visibility-wrapped self receiver with no result restriction" do
    source = visibility_receiver_method_source("receiver_missing_result")
    result = visibility_receiver_method_parse(source, "receiver-optional-result")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    visibility_receiver_method_nodes(tree).size.should eq(1)
    method = visibility_receiver_method_assert_wrapped(
      tree,
      source,
      "fetch",
      AdamasV2::DeclarationVisibility::Private,
      AdamasV2::SyntaxNodeKind::ClassDef
    )
    method.name.should eq("fetch")
    method.name_span.not_nil!.validate_for!(result.revision)
    signature = tree.resolve(method.children[1])
    signature.children.all? { |ref| tree.resolve(ref).kind.method_parameter? }.should be_true
    visibility_receiver_method_text(tree, method.span).should contain("def self.fetch")
  end

  it "keeps a non-self qualified visibility receiver tree-free" do
    source = visibility_receiver_method_source("nonself_qualified_receiver")
    result = visibility_receiver_method_parse(source, "nonself-qualified-receiver")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "keeps a top-level visibility receiver tree-free" do
    source = visibility_receiver_method_source("top_level_visibility_receiver")
    result = visibility_receiver_method_parse(source, "top-level-visibility-receiver")
    result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "admits a ClassVariable compound assignment in a wrapped receiver method body" do
    source = "class Box\n  private def self.bump : Int32\n    @@count += 1\n  end\nend\n"
    result = visibility_receiver_method_parse(source, "class-variable-opassign-body")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    visibility_receiver_method_assert_wrapped(
      tree, source, "bump", AdamasV2::DeclarationVisibility::Private, AdamasV2::SyntaxNodeKind::ClassDef
    )
    visibility_receiver_method_assert_classvar_opassign!(
      tree, source, "+", AdamasV2::SyntaxNodeKind::MethodBody, 0
    )
  end

  it "admits a ClassVariable compound assignment in a wrapped receiver call block" do
    source = "class Box\n  private def self.bump : Int32\n    values.each do\n      @@count += 1\n    end\n  end\nend\n"
    result = visibility_receiver_method_parse(source, "class-variable-call-block-opassign")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    visibility_receiver_method_assert_wrapped(
      tree, source, "bump", AdamasV2::DeclarationVisibility::Private, AdamasV2::SyntaxNodeKind::ClassDef
    )
    visibility_receiver_method_assert_classvar_opassign!(
      tree, source, "+", AdamasV2::SyntaxNodeKind::Block, 1
    )
  end
end
