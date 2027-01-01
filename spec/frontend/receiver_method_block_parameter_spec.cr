require "../spec_helper"
require "./syntax_tree_mutation_helpers"

module AdamasV2
  # Exercise the typed receiver-owner gate with a source-authentic tree and a
  # controlled parent-map mutation, separately from public tree-shape checks.
  def self.receiver_method_block_parameter_validate_owner_for_spec!(
    revision : SourceRevision,
    nodes : Array(SyntaxNode),
    parent_index : Array(Int32),
  ) : Nil
    MethodBlockParameterOwnershipValidator.new(nodes, SyntaxSourceLayout.new(revision)).validate_ownership!(parent_index)
  end
end

private def receiver_method_block_parameter_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-method-block-parameter", "mem://receiver-method-block-parameter/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_method_block_parameter_tree(source : String, label : String) : AdamasV2::SyntaxTree
  result = receiver_method_block_parameter_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}; range=#{issue.range.start_byte}..#{issue.range.end_byte}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def receiver_method_block_parameter_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def receiver_method_block_parameter_parent_index(tree : AdamasV2::SyntaxTree) : Array(Int32)
  parent_index = Array(Int32).new(tree.nodes.size, -1)
  tree.nodes.each_with_index do |node, parent|
    node.children.each do |child|
      parent_index[child.index.to_i32] = parent.to_i32
    end
  end
  parent_index
end

private def receiver_method_block_parameter_copy(
  node : AdamasV2::SyntaxNode,
  name : String? = node.name,
  children : Array(AdamasV2::NodeRef) = node.children,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    node.span,
    name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout,
    external_parameter_name: node.external_parameter_name,
    float_literal: node.float_literal
  )
end

private def receiver_method_block_parameter_as_implicit_call(node : AdamasV2::SyntaxNode) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    AdamasV2::SyntaxNodeKind::Call,
    node.span,
    node.name,
    nil,
    ([] of AdamasV2::NodeRef),
    AdamasV2::CallForm::Implicit,
    node.span
  )
end

describe "typed block parameters on receiver methods" do
  it "admits direct-self typed formals while preserving the receiver-free donor and body binding" do
    receiver_free = "class C\n def valid?(signature : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Bool\n  node_for.call(signature)\n end\nend\n"
    receiver_free_result = receiver_method_block_parameter_parse(receiver_free, "receiver-free-control")
    receiver_free_result.status.should eq(AdamasV2::ParseStatus::Complete), receiver_free_result.issue.try(&.message)
    receiver_free_result.tree.should_not be_nil

    source = "class C\n def self.valid?(signature : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Bool\n  node_for.call(signature)\n end\nend\n"
    tree = receiver_method_block_parameter_tree(source, "direct-self")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "valid?" }.not_nil!
    method.children.size.should eq(3)
    receiver = tree.resolve(method.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    receiver_method_block_parameter_text(tree, receiver.span).should eq("self")

    signature = tree.resolve(method.children[1])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature_nodes = signature.children.map { |ref| tree.resolve(ref) }
    signature_nodes.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::MethodParameter,
      AdamasV2::SyntaxNodeKind::MethodBlockParameter,
      AdamasV2::SyntaxNodeKind::Path,
    ])
    signature_nodes.first.name.should eq("signature")
    receiver_method_block_parameter_text(tree, signature_nodes.last.span).should eq("Bool")
    result_type = signature_nodes.last
    formal = signature_nodes[1]
    formal.name.should eq("node_for")
    formal.name_span.not_nil!.start_byte.should eq(source.index("node_for").not_nil!.to_i64)
    receiver_method_block_parameter_text(tree, formal.span).should eq("&node_for : NodeRef -> SyntaxNode?")

    proc_type = tree.resolve(formal.children.first)
    proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
    receiver_method_block_parameter_text(tree, proc_type.header_span.not_nil!).should eq("->")
    inputs = tree.resolve(proc_type.children.first)
    inputs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcTypeInputs)
    inputs.children.size.should eq(1)
    receiver_method_block_parameter_text(tree, tree.resolve(inputs.children.first).span).should eq("NodeRef")
    proc_output = tree.resolve(proc_type.children.last)
    receiver_method_block_parameter_text(tree, proc_output.span).should eq("SyntaxNode?")
    proc_type.span.end_byte.should eq(proc_output.span.end_byte)
    result_type.span.start_byte.should be > proc_type.span.end_byte

    body_use_start = source.rindex("node_for.call").not_nil!.to_i64
    body_use = tree.nodes.find { |node| node.span.start_byte == body_use_start }.not_nil!
    body_use.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_use.name.should eq("node_for")
  end

  it "uses the common recursive type grammar under private direct-self ownership" do
    fixtures = [
      {
        "private-self-typeof-qualified",
        "class ReceiverQualifiedHost\n private def self.valid?(signature : SyntaxNode, &node_for : typeof(signature) -> ::Crystal::Syntax::SyntaxNode?) : Bool\n  node_for.call(signature)\n end\nend\n",
        ["typeof(signature)"],
        "::Crystal::Syntax::SyntaxNode?",
      },
      {
        "private-self-multi-input-recursive",
        "class ReceiverQualifiedHost\n private def self.valid?(signature : SyntaxNode, &node_for : NodeRef?, Array(String | Nil) -> Hash(String, Int32?)) : Bool\n  node_for.call(signature)\n end\nend\n",
        ["NodeRef?", "Array(String | Nil)"],
        "Hash(String, Int32?)",
      },
    ] of Tuple(String, String, Array(String), String)

    fixtures.each do |label, source, expected_inputs, expected_output|
      tree = receiver_method_block_parameter_tree(source, label)
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "valid?" }.not_nil!
      method.children.size.should eq(3)
      receiver = tree.resolve(method.children.first)
      receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
      receiver_method_block_parameter_text(tree, receiver.span).should eq("self")

      visibility = tree.nodes.find do |node|
        node.kind.visibility_modifier? && node.children.first? == method.ref
      end.not_nil!
      visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
      visibility.span.start_byte.should eq(source.index("private").not_nil!.to_i64)

      signature = tree.resolve(method.children[1])
      signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
      signature_nodes = signature.children.map { |ref| tree.resolve(ref) }
      signature_nodes.size.should eq(3)
      signature_nodes.first.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
      signature_nodes.first.name.should eq("signature")
      formal = signature_nodes[1]
      formal.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBlockParameter)
      formal.name.should eq("node_for")
      signature_nodes.last.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      receiver_method_block_parameter_text(tree, signature_nodes.last.span).should eq("Bool")
      receiver_method_block_parameter_text(tree, signature_nodes.last.span).should eq("Bool")

      proc_type = tree.resolve(formal.children.first)
      proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
      inputs = tree.resolve(proc_type.children.first)
      inputs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcTypeInputs)
      inputs.children.map { |ref| receiver_method_block_parameter_text(tree, tree.resolve(ref).span) }
        .should eq(expected_inputs)
      output = tree.resolve(proc_type.children.last)
      receiver_method_block_parameter_text(tree, output.span).should eq(expected_output)
      proc_type.span.end_byte.should eq(output.span.end_byte)
      signature_nodes.last.span.start_byte.should be > output.span.end_byte

      if label == "private-self-typeof-qualified"
        typeof_node = tree.nodes.find(&.kind.type_of?).not_nil!
        typeof_node.children.size.should eq(1)
        operand = tree.resolve(typeof_node.children.first)
        operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        operand.name.should eq("signature")
        receiver_method_block_parameter_text(tree, operand.span).should eq("signature")
        receiver_method_block_parameter_text(tree, typeof_node.span).should eq("typeof(signature)")

        forged_error = expect_raises(ArgumentError) do
          SyntaxTreeMutationHelpers.rebase_reachable(tree, "receiver-proc-typeof-forged-implicit-call") do |node|
            node.ref == operand.ref ? receiver_method_block_parameter_as_implicit_call(node) : node
          end
        end
        forged_error.message.not_nil!.should eq("Method signature binding: implicit Call for bound local signature must be a Var")
      else
        inputs.children.size.should eq(2)
        tree.resolve(inputs.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
        output.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
      end

      body_use_start = source.rindex("node_for.call").not_nil!.to_i64
      body_use = tree.nodes.find { |node| node.span.start_byte == body_use_start }.not_nil!
      body_use.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      body_use.name.should eq("node_for")
    end
  end

  it "admits direct-self typed callbacks in module and protected method owners" do
    fixtures = [
      {
        "module-direct-self",
        "module ReceiverQualifiedHost\n def self.valid?(signature : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Bool\n  node_for.call(signature)\n end\nend\n",
        AdamasV2::SyntaxNodeKind::ModuleDef,
        nil,
      },
      {
        "protected-direct-self",
        "class ReceiverQualifiedHost\n protected def self.valid?(signature : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Bool\n  node_for.call(signature)\n end\nend\n",
        AdamasV2::SyntaxNodeKind::ClassDef,
        AdamasV2::DeclarationVisibility::Protected,
      },
    ] of Tuple(String, String, AdamasV2::SyntaxNodeKind, AdamasV2::DeclarationVisibility?)

    fixtures.each do |label, source, owner_kind, visibility_value|
      tree = receiver_method_block_parameter_tree(source, label)
      tree.nodes.any? { |node| node.kind == owner_kind }.should be_true
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "valid?" }.not_nil!
      method.children.size.should eq(3)
      tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)

      signature = tree.resolve(method.children[1])
      signature_nodes = signature.children.map { |ref| tree.resolve(ref) }
      signature_nodes.map(&.kind).should eq([
        AdamasV2::SyntaxNodeKind::MethodParameter,
        AdamasV2::SyntaxNodeKind::MethodBlockParameter,
        AdamasV2::SyntaxNodeKind::Path,
      ])
      receiver_method_block_parameter_text(tree, signature_nodes.last.span).should eq("Bool")
      callback = signature_nodes[1]
      callback.name.should eq("node_for")
      receiver_method_block_parameter_text(tree, callback.span).should eq("&node_for : NodeRef -> SyntaxNode?")

      if visibility_value
        visibility = tree.nodes.find do |node|
          node.kind.visibility_modifier? && node.children.first? == method.ref
        end.not_nil!
        visibility.visibility.should eq(visibility_value)
      else
        tree.nodes.none?(&.kind.visibility_modifier?).should be_true
      end

      use_start = source.rindex("node_for.call").not_nil!.to_i64
      use = tree.nodes.find { |node| node.span.start_byte == use_start }.not_nil!
      use.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      use.name.should eq("node_for")
    end
  end

  it "keeps an anonymous typed callback unbound on a direct-self method" do
    source = "class C\n def self.valid?(signature : SyntaxNode, & : NodeRef? -> Array(SyntaxNode | Nil)) : Bool\n  callback\n end\nend\n"
    tree = receiver_method_block_parameter_tree(source, "anonymous-direct-self")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "valid?" }.not_nil!
    signature = tree.resolve(method.children[1])
    signature_nodes = signature.children.map { |ref| tree.resolve(ref) }
    formal = signature_nodes.find(&.kind.method_block_parameter?).not_nil!
    formal.name.should be_nil
    formal.name_span.should be_nil
    receiver_method_block_parameter_text(tree, formal.header_span.not_nil!).should eq("&")
    proc_type = tree.resolve(formal.children.first)
    proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
    receiver_method_block_parameter_text(tree, tree.resolve(proc_type.children.last).span)
      .should eq("Array(SyntaxNode | Nil)")

    callback_start = source.rindex("callback").not_nil!.to_i64
    callback = tree.nodes.find { |node| node.span.start_byte == callback_start }.not_nil!
    callback.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    callback.call_form.should eq(AdamasV2::CallForm::Implicit)
    tree.nodes.none? { |node| node.kind.var? && node.name == "callback" }.should be_true
  end

  it "admits a named zero-input typed callback on a direct-self method" do
    source = "class C\n def self.pending(&callback : -> NodeRef) : Int32\n  1\n end\nend\n"
    tree = receiver_method_block_parameter_tree(source, "direct-self-zero-input")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "pending" }.not_nil!
    signature = tree.resolve(method.children[1])
    formal = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_block_parameter?).not_nil!
    formal.name.should eq("callback")
    proc_type = tree.resolve(formal.children.first)
    inputs = tree.resolve(proc_type.children.first)
    inputs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcTypeInputs)
    inputs.children.should be_empty
    receiver_method_block_parameter_text(tree, tree.resolve(proc_type.children.last).span).should eq("NodeRef")
  end

  it "admits a named multi-input wildcard callback on a direct-self method" do
    source = "class C\n def self.parse(&callback : String, Bool -> _) : Int32\n  0\n end\nend\n"
    tree = receiver_method_block_parameter_tree(source, "direct-self-wildcard-output")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "parse" }.not_nil!
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)

    signature = tree.resolve(method.children[1])
    signature_nodes = signature.children.map { |ref| tree.resolve(ref) }
    formal = signature_nodes.first
    formal.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBlockParameter)
    formal.name.should eq("callback")

    proc_type = tree.resolve(formal.children.first)
    inputs = tree.resolve(proc_type.children.first)
    inputs.children.map { |ref| receiver_method_block_parameter_text(tree, tree.resolve(ref).span) }
      .should eq(["String", "Bool"])
    output = tree.resolve(proc_type.children.last)
    output.kind.should eq(AdamasV2::SyntaxNodeKind::WildcardType)
    receiver_method_block_parameter_text(tree, output.span).should eq("_")
    proc_type.span.end_byte.should eq(output.span.end_byte)
    signature_nodes.last.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    receiver_method_block_parameter_text(tree, signature_nodes.last.span).should eq("Int32")
  end

  it "keeps typed receiver callbacks limited to concrete methods" do
    ordinary_source = "abstract class C\n abstract def self.valid?(signature : SyntaxNode) : Bool\nend\n"
    ordinary = receiver_method_block_parameter_parse(ordinary_source, "abstract-self-ordinary-control")
    ordinary.status.should eq(AdamasV2::ParseStatus::Complete), ordinary.issue.try(&.message)
    ordinary.tree.not_nil!.nodes.any? { |node| node.kind.abstract_method_def? && node.name == "valid?" }.should be_true

    typed_source = "abstract class C\n abstract def self.valid?(signature : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Bool\nend\n"
    typed = receiver_method_block_parameter_parse(typed_source, "abstract-self-typed-control")
    typed.status.should eq(AdamasV2::ParseStatus::Unsupported), typed.issue.try(&.message)
    typed.tree.should be_nil
    typed.root.should be_nil
    typed.issue.not_nil!.message.should eq("receiver-qualified methods do not admit this special parameter form")
  end

  it "keeps defaulted, duplicate, malformed, and non-final receiver formals closed" do
    sources = [
      {"defaulted", "class C\n def self.valid?(&node_for = nil) : Bool\n  true\n end\nend\n", AdamasV2::ParseStatus::Unsupported},
      {"untyped-non-final", "class C\n def self.valid?(&node_for, value : Int32) : Bool\n  true\n end\nend\n", AdamasV2::ParseStatus::Rejected},
      {"untyped-duplicate", "class C\n def self.valid?(&callback, &another) : Bool\n  true\n end\nend\n", AdamasV2::ParseStatus::Rejected},
      {"duplicate", "class C\n def self.valid?(&callback : -> NodeRef, &another : -> NodeRef) : Bool\n  true\n end\nend\n", AdamasV2::ParseStatus::Rejected},
      {"non-final", "class C\n def self.valid?(&callback : -> NodeRef, value : Int32) : Bool\n  true\n end\nend\n", AdamasV2::ParseStatus::Rejected},
      {"malformed-proc-type", "class C\n def self.valid?(&node_for : NodeRef SyntaxNode?) : Bool\n  true\n end\nend\n", AdamasV2::ParseStatus::Rejected},
    ] of Tuple(String, String, AdamasV2::ParseStatus)

    sources.each do |label, source, expected_status|
      result = receiver_method_block_parameter_parse(source, "closed-#{label}")
      result.status.should eq(expected_status), "#{label}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
      result.root.should be_nil
      result.issue.should_not be_nil
    end
  end

  it "reads untyped formals and binds only a named one" do
    {
      "class C\n def self.each(&)\n  yield 1\n end\nend\n"                                          => {nil, "&", 0},
      "class C\n def self.each(x : Int32, &block) : Nil\n  block.call(x)\n end\nend\n"              => {"block", "&block", 1},
      "module C\n private def self.each(\n  x : Int32,\n  &block\n )\n  block.call(x)\n end\nend\n" => {"block", "&block", 1},
      "enum C\n A\n\n def self.each(x, &block)\n  @@last ||= x\n  block.call(x)\n end\nend\n"       => {"block", "&block", 1},
      "enum C\n A\n\n def self.each(&)\n  yield A\n end\nend\n"                                     => {nil, "&", 0},
    }.each do |source, (name, text, uses)|
      tree = receiver_method_block_parameter_tree(source, "untyped")
      formal = tree.nodes.find(&.kind.method_block_parameter?).not_nil!
      {formal.name, formal.children.size, receiver_method_block_parameter_text(tree, formal.span)}.should eq({name, 0, text})
      tree.nodes.count { |node| node.kind.var? && node.name == "block" }.should eq(uses)
    end
  end

  it "rejects an untyped formal whose name or span differs from the source" do
    source = "class C\n def self.each(x : Int32, &block) : Nil\n  block.call(x)\n end\nend\n"
    tree = receiver_method_block_parameter_tree(source, "untyped-forgery-donor")
    formal = tree.nodes.find(&.kind.method_block_parameter?).not_nil!
    SyntaxTreeMutationHelpers.rebase_reachable(tree, "untyped-formal-control") { |node| node }
    {"other", nil}.each do |name|
      expect_raises(ArgumentError) do
        SyntaxTreeMutationHelpers.rebase_reachable(tree, "untyped-formal-name") do |node|
          node.ref == formal.ref ? receiver_method_block_parameter_copy(node, name: name) : node
        end
      end
    end
  end

  it "requires an enum for the owner of an enum receiver method" do
    source = "enum C\n A\n\n def self.each(x : Int32, &block)\n  block.call(x)\n end\nend\n"
    tree = receiver_method_block_parameter_tree(source, "enum-owner-map")
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    body = tree.nodes.find(&.kind.enum_body?).not_nil!
    parent_index = receiver_method_block_parameter_parent_index(tree)
    AdamasV2.receiver_method_block_parameter_validate_owner_for_spec!(tree.revision, tree.nodes, parent_index)
    {method, body}.each do |node|
      forged = parent_index.dup
      forged[node.ref.index.to_i32] = -1
      expect_raises(ArgumentError, "MethodBlockParameter requires an authenticated nominal MethodDef owner") do
        AdamasV2.receiver_method_block_parameter_validate_owner_for_spec!(tree.revision, tree.nodes, forged)
      end
    end
  end

  it "rejects a direct-self typed formal detached from its nominal method owner" do
    source = "class C\n def self.valid?(signature : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Bool\n  node_for\n end\nend\n"
    tree = receiver_method_block_parameter_tree(source, "detached-owner-donor")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "valid?" }.not_nil!
    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, method.ref, "detached-receiver-method-owner") { |node| node }
    end
    error.message.not_nil!.should contain("MethodBlockParameter")
  end

  it "requires the typed formal's method owner in the derived owner map" do
    source = "class C\n def self.valid?(signature : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Bool\n  node_for\n end\nend\n"
    tree = receiver_method_block_parameter_tree(source, "forged-owner-map")
    formal = tree.nodes.find(&.kind.method_block_parameter?).not_nil!
    signature = tree.nodes.find(&.kind.method_signature?).not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "valid?" }.not_nil!
    signature.children.should contain(formal.ref)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)

    parent_index = receiver_method_block_parameter_parent_index(tree)
    AdamasV2.receiver_method_block_parameter_validate_owner_for_spec!(tree.revision, tree.nodes, parent_index)

    # Keep the authentic method and signature nodes intact; corrupt only the
    # derived edge from the method to its nominal member owner.
    parent_index[method.ref.index.to_i32] = -1
    error = expect_raises(ArgumentError) do
      AdamasV2.receiver_method_block_parameter_validate_owner_for_spec!(tree.revision, tree.nodes, parent_index)
    end
    error.message.not_nil!.should eq("MethodBlockParameter requires an authenticated nominal MethodDef owner")
  end

  it "rejects a forged self receiver while preserving the source-authentic owner" do
    source = "class C\n def self.valid?(signature : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Bool\n  node_for\n end\nend\n"
    tree = receiver_method_block_parameter_tree(source, "forged-self-owner-donor")
    self_receiver = tree.nodes.find(&.kind.method_self_receiver?).not_nil!
    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "forged-receiver-method-owner") do |node|
        node.ref == self_receiver.ref ? receiver_method_block_parameter_copy(node, name: "other") : node
      end
    end
    error.message.not_nil!.should_not be_empty
  end

  it "keeps the receiver callback final before the independent method result type" do
    source = "class C\n def self.valid?(signature : SyntaxNode, &node_for : NodeRef -> SyntaxNode?) : Bool\n  node_for\n end\nend\n"
    tree = receiver_method_block_parameter_tree(source, "result-slot-order-donor")
    signature = tree.nodes.find(&.kind.method_signature?).not_nil!
    signature_nodes = signature.children.map { |ref| tree.resolve(ref) }
    formal = signature_nodes.find(&.kind.method_block_parameter?).not_nil!
    result_type = signature_nodes.last
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "receiver-proc-result-slot-forgery") do |node|
        if node.ref == signature.ref
          receiver_method_block_parameter_copy(node, children: [signature.children[0], result_type.ref, formal.ref])
        else
          node
        end
      end
    end
  end
end
