require "../spec_helper"
require "./syntax_tree_mutation_helpers"

module AdamasV2
  # Expose the ownership pass only to this spec so it can distinguish a
  # forged owner index from the public tree's ordinary shape validation.
  def self.typed_method_block_parameter_validate_ownership_for_spec!(
    revision : SourceRevision,
    nodes : Array(SyntaxNode),
    parent_index : Array(Int32),
  ) : Nil
    MethodBlockParameterOwnershipValidator.new(nodes, SyntaxSourceLayout.new(revision)).validate_ownership!(parent_index)
  end

  def self.typed_method_block_parameter_validate_wildcard_span_for_spec!(
    source : String,
    start_byte : Int64,
    end_byte : Int64,
    value : String? = nil,
  ) : Nil
    revision = SourceRevision.capture(
      SourceUnitKey.new("typed-method-block-parameter-wildcard-shape", "mem://typed-method-block-parameter/wildcard-shape", "root"),
      source.to_slice
    )
    arena = ArenaId.create(revision, "wildcard-shape-forgery")
    node = SyntaxNode.new(
      NodeRef.new(arena, 0_i64),
      SyntaxNodeKind::WildcardType,
      SourceSpan.new(revision, start_byte, end_byte),
      nil,
      value,
      [] of NodeRef
    )
    input = SyntaxNodeShapeInput.new(revision, node, [] of SyntaxNode, [] of SyntaxNode)
    MethodBlockParameterShapeValidator.new(revision).validate!(input)
  end

  def self.typed_method_block_parameter_validate_proc_type_shape_for_spec!(
    revision : SourceRevision,
    node : SyntaxNode,
    children : Array(SyntaxNode),
  ) : Nil
    input = SyntaxNodeShapeInput.new(revision, node, children, children)
    MethodBlockParameterShapeValidator.new(revision).validate!(input)
  end
end

private def typed_method_block_parameter_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("typed-method-block-parameter-#{label}", "mem://typed-method-block-parameter/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def typed_method_block_parameter_tree(source : String, label : String) : AdamasV2::SyntaxTree
  result = typed_method_block_parameter_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}; range=#{issue.range.start_byte}..#{issue.range.end_byte}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def typed_method_block_parameter_unsupported(source : String, label : String) : Nil
  result = typed_method_block_parameter_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
end

private def typed_method_block_parameter_rejected(source : String, label : String) : Nil
  result = typed_method_block_parameter_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.not_nil!.code.should_not eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
end

private def typed_method_block_parameter_source(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def typed_method_block_parameter_type_shape(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  case node.kind
  when AdamasV2::SyntaxNodeKind::Path
    segments = node.children.map { |ref| tree.resolve(ref).name.not_nil! }.join("::")
    "#{node.path_is_absolute ? "::" : ""}#{segments}"
  when AdamasV2::SyntaxNodeKind::GenericType
    children = node.children.map { |ref| typed_method_block_parameter_type_shape(tree, tree.resolve(ref)) }
    "#{children.first}(#{children.skip(1).join(", ")})"
  when AdamasV2::SyntaxNodeKind::NilableType
    "#{typed_method_block_parameter_type_shape(tree, tree.resolve(node.children.first))}?"
  when AdamasV2::SyntaxNodeKind::GroupedType
    "(#{typed_method_block_parameter_type_shape(tree, tree.resolve(node.children.first))})"
  when AdamasV2::SyntaxNodeKind::UnionType
    node.children.map { |ref| typed_method_block_parameter_type_shape(tree, tree.resolve(ref)) }.join(" | ")
  when AdamasV2::SyntaxNodeKind::TypeOf
    operands = node.children.map { |ref| typed_method_block_parameter_type_shape(tree, tree.resolve(ref)) }.join(", ")
    "typeof(#{operands})"
  when AdamasV2::SyntaxNodeKind::TupleType
    elements = node.children.map { |ref| typed_method_block_parameter_type_shape(tree, tree.resolve(ref)) }
    "{#{elements.join(", ")}}"
  when AdamasV2::SyntaxNodeKind::SelfType
    "self"
  when AdamasV2::SyntaxNodeKind::Var
    node.name.not_nil!
  else
    node.kind.to_s
  end
end

private def typed_method_block_parameter_as_implicit_call(node : AdamasV2::SyntaxNode) : AdamasV2::SyntaxNode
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

private def typed_method_block_parameter_as_self_type(node : AdamasV2::SyntaxNode) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    AdamasV2::SyntaxNodeKind::SelfType,
    node.span,
    nil,
    "self",
    [] of AdamasV2::NodeRef
  )
end

private def typed_method_block_parameter_copy(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
  name : String? = node.name,
  name_span : AdamasV2::SourceSpan? = node.name_span,
  header_span : AdamasV2::SourceSpan? = node.header_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref, node.kind, span, name, node.value, children, node.call_form,
    name_span, node.path_is_absolute, node.is_struct, node.is_abstract,
    node.visibility, node.end_span, node.integer_literal, node.block_parameters,
    header_span
  )
end

private def typed_method_block_parameter_rebuild(
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes
  nodes[ref.index.to_i32] = replacement
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def typed_method_block_parameter_parent_index(tree : AdamasV2::SyntaxTree) : Array(Int32)
  parent_index = Array(Int32).new(tree.nodes.size, -1)
  tree.nodes.each_with_index do |node, parent|
    node.children.each do |child|
      parent_index[child.index.to_i32] = parent.to_i32
    end
  end
  parent_index
end

describe "typed method block parameters" do
  it "composes self input and nullable output types in a named callback signature" do
    source = "class Digest\n  def digest(&callback : self -> self?) : Bytes\n    callback\n  end\nend\n"
    tree = typed_method_block_parameter_tree(source, "digest-self-input-output")

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "digest" }.not_nil!
    method.children.size.should eq(2)
    signature = tree.resolve(method.children.first)
    formal = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_block_parameter?).not_nil!
    formal.name.should eq("callback")
    proc_type = tree.resolve(formal.children.first)
    proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
    inputs = tree.resolve(proc_type.children.first)
    inputs.children.size.should eq(1)
    input = tree.resolve(inputs.children.first)
    input.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    typed_method_block_parameter_source(tree, input.span).should eq("self")
    output = tree.resolve(proc_type.children.last)
    output.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    output_child = tree.resolve(output.children.first)
    output_child.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    typed_method_block_parameter_source(tree, output_child.span).should eq("self")
    method_result = tree.resolve(signature.children.last)
    method_result.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    typed_method_block_parameter_source(tree, method_result.span).should eq("Bytes")

    callback_use_offset = source.rindex("callback").not_nil!.to_i64
    callback_use = tree.nodes.find { |node| node.span.start_byte == callback_use_offset }.not_nil!
    callback_use.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    callback_use.name.should eq("callback")
  end

  it "parses the anonymous Digest callback signature with a self input and omitted Proc output" do
    source = "class Digest\n  def digest(& : self ->) : Bytes\n    nil\n  end\nend\n"
    tree = typed_method_block_parameter_tree(source, "digest-anonymous-self-input")

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "digest" }.not_nil!
    signature = tree.resolve(method.children.first)
    formal = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_block_parameter?).not_nil!
    formal.name.should be_nil
    formal.name_span.should be_nil
    proc_type = tree.resolve(formal.children.first)
    proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
    proc_type.children.size.should eq(1)
    inputs = tree.resolve(proc_type.children.first)
    inputs.children.size.should eq(1)
    input = tree.resolve(inputs.children.first)
    input.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    typed_method_block_parameter_source(tree, input.span).should eq("self")
    typed_method_block_parameter_source(tree, proc_type.span).should eq("self ->")
    typed_method_block_parameter_source(tree, formal.span).should eq("& : self ->")
    typed_method_block_parameter_source(tree, tree.resolve(signature.children.last).span).should eq("Bytes")
  end

  it "keeps self as the common type atom in aliases, tuple/generic slots, and function signatures" do
    source = "alias SelfAlias = self\ndef free_self(value : {self, Array(self)}) : self\n  nil\nend\n"
    tree = typed_method_block_parameter_tree(source, "recursive-self-common-type-slots")

    alias_node = tree.nodes.find(&.kind.type_alias?).not_nil!
    alias_value = tree.resolve(alias_node.children.last)
    alias_value.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    typed_method_block_parameter_source(tree, alias_value.span).should eq("self")

    signature = tree.nodes.find(&.kind.function_signature?).not_nil!
    parameter = tree.resolve(signature.children.first)
    tuple = tree.resolve(parameter.children.first)
    tuple.kind.to_s.should eq("TupleType")
    tuple.children.size.should eq(2)
    typed_method_block_parameter_type_shape(tree, tuple).should eq("{self, Array(self)}")
    direct_self = tree.resolve(tuple.children.first)
    direct_self.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    typed_method_block_parameter_source(tree, direct_self.span).should eq("self")
    array = tree.resolve(tuple.children.last)
    array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(array.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    result = tree.resolve(signature.children.last)
    result.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    typed_method_block_parameter_source(tree, result.span).should eq("self")

    tree.nodes.select(&.kind.self_type?).each do |node|
      node.span.validate_for!(tree.revision)
      typed_method_block_parameter_source(tree, node.span).should eq("self")
    end
  end

  it "rejects a source-matching self value forged into the type-only SelfType role" do
    source = "def self_value(value : self) : self\n  self\nend\n"
    tree = typed_method_block_parameter_tree(source, "self-type-role-forgery")
    self_value = tree.nodes.find { |node| node.kind.var? && node.name == "self" }.not_nil!
    typed_method_block_parameter_source(tree, self_value.span).should eq("self")

    identity = SyntaxTreeMutationHelpers.rebase_reachable(tree, "self-type-role-valid-rebase") { |node| node }
    identity.resolve(identity.root).kind.should eq(tree.resolve(tree.root).kind)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "self-type-role-forged-value") do |node|
        node.ref == self_value.ref ? typed_method_block_parameter_as_self_type(node) : node
      end
    end
    error.message.should eq("SelfType must occupy an authenticated common type child slot")
  end

  it "preserves recursive self input and output in a direct-self method callback type" do
    source = "class CallbackHost\n  def self.valid?(&callback : self -> self?) : Bool\n    callback\n  end\nend\n"
    tree = typed_method_block_parameter_tree(source, "direct-self-callback-type")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "valid?" }.not_nil!
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    formal = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_block_parameter?).not_nil!
    proc_type = tree.resolve(formal.children.first)
    proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
    inputs = tree.resolve(proc_type.children.first)
    tree.resolve(inputs.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    output = tree.resolve(proc_type.children.last)
    output.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.resolve(output.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
  end

  it "preserves the same self type through a protected direct-self method owner" do
    source = "class CallbackHost\n  protected def self.valid?(&callback : self -> self?) : Bool\n    callback\n  end\nend\n"
    tree = typed_method_block_parameter_tree(source, "protected-direct-self-callback-type")

    visibility = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    visibility.visibility.should eq(AdamasV2::DeclarationVisibility::Protected)
    method = tree.resolve(visibility.children.first)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    formal = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_block_parameter?).not_nil!
    proc_type = tree.resolve(formal.children.first)
    inputs = tree.resolve(proc_type.children.first)
    input = tree.resolve(inputs.children.first)
    input.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    typed_method_block_parameter_source(tree, input.span).should eq("self")
    output = tree.resolve(proc_type.children.last)
    output.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    output_self = tree.resolve(output.children.first)
    output_self.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    typed_method_block_parameter_source(tree, output_self.span).should eq("self")
  end

  it "preserves zero, one, and multiple Proc inputs, optional output, and body binding" do
    fixtures = [
      {
        "zero-input-explicit-output",
        "class CallbackHost\n def parse(&parse_index : -> NodeRef) : Int32\n  parse_index\n end\nend\n",
        "parse",
        "parse_index",
        [] of String,
        "NodeRef",
        true,
      },
      {
        "one-input-explicit-output",
        "class CallbackHost\n def lookup(&resolve : StatementContext -> NodeRef) : Int32\n  resolve\n end\nend\n",
        "lookup",
        "resolve",
        ["StatementContext"],
        "NodeRef",
        true,
      },
      {
        "block-formal-is-not-an-implicit-method-result",
        "class CallbackHost\n def stream(&start : -> NodeRef)\n  start\n end\nend\n",
        "stream",
        "start",
        [] of String,
        "NodeRef",
        false,
      },
      {
        "ordered-multiple-inputs",
        "class CallbackHost\n def validate(&check : StatementContext, NodeRef -> NodeRef) : Int32\n  check\n end\nend\n",
        "validate",
        "check",
        ["StatementContext", "NodeRef"],
        "NodeRef",
        true,
      },
      {
        "one-input-omitted-output-after-ordinary-parameter",
        "class CallbackHost\n def accept(context : Int32, &consume : StatementContext ->) : Int32\n  consume\n end\nend\n",
        "accept",
        "consume",
        ["StatementContext"],
        nil,
        true,
      },
    ] of Tuple(String, String, String, String, Array(String), String?, Bool)

    fixtures.each do |label, source, method_name, formal_name, expected_inputs, expected_output, has_result|
      tree = typed_method_block_parameter_tree(source, label)
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == method_name }.not_nil!
      method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
      method.children.size.should eq(2)
      signature = tree.resolve(method.children[0])
      signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
      signature_children = signature.children.map { |ref| tree.resolve(ref) }
      formal_index = signature_children.index! { |node| node.kind.method_block_parameter? }
      formal = signature_children[formal_index]
      formal.name.should eq(formal_name)
      formal.name_span.should_not be_nil
      formal.name_span.not_nil!.start_byte.should eq(source.index(formal_name).not_nil!.to_i64)
      typed_method_block_parameter_source(tree, formal.header_span.not_nil!).should eq("&")
      typed_method_block_parameter_source(tree, formal.name_span.not_nil!).should eq(formal_name)
      formal_start = source.index("&#{formal_name}").not_nil!.to_i64
      formal.span.start_byte.should eq(formal_start)

      proc_type = tree.resolve(formal.children.first)
      proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
      typed_method_block_parameter_source(tree, proc_type.header_span.not_nil!).should eq("->")
      expected_proc = expected_inputs.empty? ? "->" : expected_inputs.join(", ") + " ->"
      expected_proc += " #{expected_output}" if expected_output
      typed_method_block_parameter_source(tree, proc_type.span).should eq(expected_proc)
      expected_formal = "&#{formal_name} : #{expected_proc}"
      typed_method_block_parameter_source(tree, formal.span).should eq(expected_formal)
      inputs = tree.resolve(proc_type.children.first)
      inputs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcTypeInputs)
      input_texts = inputs.children.map { |ref| typed_method_block_parameter_source(tree, tree.resolve(ref).span) }
      input_texts.should eq(expected_inputs)
      if expected_inputs.empty?
        inputs.span.start_byte.should eq(proc_type.header_span.not_nil!.start_byte)
        inputs.span.end_byte.should eq(proc_type.header_span.not_nil!.start_byte)
      end

      if expected_output
        proc_type.children.size.should eq(2)
        output = tree.resolve(proc_type.children.last)
        typed_method_block_parameter_source(tree, output.span).should eq(expected_output)
      else
        proc_type.children.size.should eq(1)
      end

      if has_result
        signature_children.last.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
        signature_children.last.ref.should_not eq(formal.ref)
      else
        signature_children.size.should eq(1)
        signature_children.first.ref.should eq(formal.ref)
      end

      body_occurrence = source.rindex(formal_name).not_nil!.to_i64
      body_reference = tree.nodes.find do |node|
        node.kind.var? && node.name == formal_name && node.span.start_byte == body_occurrence
      end
      body_reference.should_not be_nil, "#{label}: body use must remain a bound Var"
    end
  end

  it "uses shared recursive type syntax for named and anonymous Proc formals" do
    fixtures = [
      {
        "named-nilable-and-nested-generic",
        "class CallbackHost\n def run(&callback : NodeRef? -> Array(Hash(String, Int32?))) : Int32\n  callback\n end\nend\n",
        "callback",
        ["NodeRef?"],
        "Array(Hash(String, Int32?))",
      },
      {
        "qualified-and-absolute-paths",
        "class CallbackHost\n def run(&callback : Foo::Bar -> ::Foo::Baz) : Int32\n  callback\n end\nend\n",
        "callback",
        ["Foo::Bar"],
        "::Foo::Baz",
      },
      {
        "anonymous-grouped-union-and-generic-proc-inputs",
        "class CallbackHost\n def run(& : (Foo::Bar? | ::Foo::Baz), Proc(NodeRef, Bool) -> (String | Nil)) : Int32\n  callback\n end\nend\n",
        nil,
        ["(Foo::Bar? | ::Foo::Baz)", "Proc(NodeRef, Bool)"],
        "(String | Nil)",
      },
      {
        "typeof-binding-in-input-and-nested-generic-output",
        "class CallbackHost\n def run(value : Int32, &callback : typeof(value) -> Array(typeof(value) | Nil)) : Int32\n  callback\n end\nend\n",
        "callback",
        ["typeof(value)"],
        "Array(typeof(value) | Nil)",
      },
      {
        "typeof-binding-in-direct-proc-output",
        "class CallbackHost\n def run(value : Int32, &callback : NodeRef -> typeof(value)) : Int32\n  callback\n end\nend\n",
        "callback",
        ["NodeRef"],
        "typeof(value)",
      },
      {
        "multiple-composed-inputs-and-nested-qualified-output",
        "class CallbackHost\n def run(& : NodeRef?, Array(String | Nil) -> Hash(::Foo::Key, Foo::Value?)) : Int32\n  callback\n end\nend\n",
        nil,
        ["NodeRef?", "Array(String | Nil)"],
        "Hash(::Foo::Key, Foo::Value?)",
      },
    ] of Tuple(String, String, String?, Array(String), String)

    fixtures.each do |label, source, formal_name, expected_inputs, expected_output|
      tree = typed_method_block_parameter_tree(source, label)
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
      method.children.size.should eq(2)
      signature = tree.resolve(method.children.first)
      signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
      signature_children = signature.children.map { |ref| tree.resolve(ref) }
      formal = signature_children.find(&.kind.method_block_parameter?).not_nil!
      formal.name.should eq(formal_name)
      formal.header_span.should_not be_nil
      typed_method_block_parameter_source(tree, formal.header_span.not_nil!).should eq("&")
      proc_type = tree.resolve(formal.children.first)
      proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
      typed_method_block_parameter_source(tree, proc_type.span).should eq(
        "#{expected_inputs.join(", ")}#{expected_inputs.empty? ? "" : " "}-> #{expected_output}"
      )
      typed_method_block_parameter_source(tree, formal.span).should eq(
        "&#{formal_name ? formal_name : ""} : #{typed_method_block_parameter_source(tree, proc_type.span)}"
      )

      inputs = tree.resolve(proc_type.children.first)
      inputs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcTypeInputs)
      input_nodes = inputs.children.map { |ref| tree.resolve(ref) }
      input_nodes.map { |node| typed_method_block_parameter_type_shape(tree, node) }.should eq(expected_inputs)
      typed_method_block_parameter_source(tree, inputs.span).should eq(expected_inputs.join(", "))
      output = tree.resolve(proc_type.children.last)
      typed_method_block_parameter_type_shape(tree, output).should eq(expected_output)
      typed_method_block_parameter_source(tree, output.span).should eq(expected_output)

      method_result = signature_children.last
      method_result.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      typed_method_block_parameter_source(tree, method_result.span).should eq("Int32")
      formal.span.end_byte.should eq(output.span.end_byte)
      proc_type.span.end_byte.should eq(output.span.end_byte)

      callback_offset = source.rindex("callback").not_nil!.to_i64
      callback_use = tree.nodes.find { |node| node.span.start_byte == callback_offset }.not_nil!
      if formal_name
        callback_use.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        callback_use.name.should eq("callback")
      else
        callback_use.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        callback_use.call_form.should eq(AdamasV2::CallForm::Implicit)
        tree.nodes.count { |node| node.kind.var? && node.name == "callback" }.should eq(0)
      end

      if label.starts_with?("typeof-binding")
        ordinary = signature_children.find { |node| node.kind.method_parameter? && node.name == "value" }.not_nil!
        typed_method_block_parameter_source(tree, ordinary.span).should eq("value : Int32")
        typeof_nodes = tree.nodes.select(&.kind.type_of?)
        expected_typeof_count = label == "typeof-binding-in-input-and-nested-generic-output" ? 2 : 1
        typeof_nodes.size.should eq(expected_typeof_count)
        typeof_nodes.each do |typeof_node|
          typeof_node.children.size.should eq(1)
          operand = tree.resolve(typeof_node.children.first)
          operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
          operand.name.should eq("value")
          typed_method_block_parameter_source(tree, operand.span).should eq("value")
        end

        operand = tree.resolve(typeof_nodes.first.children.first)
        forged_error = expect_raises(ArgumentError) do
          SyntaxTreeMutationHelpers.rebase_reachable(tree, "proc-formal-typeof-forged-unbound-call") do |node|
            node.ref == operand.ref ? typed_method_block_parameter_as_implicit_call(node) : node
          end
        end
        forged_error.message.should eq("Method signature binding: implicit Call for bound local value must be a Var")
      end
    end
  end

  it "admits omitted outputs for zero through three inputs on named and anonymous formals" do
    formals = [
      {"named", "&callback : ", "callback"},
      {"anonymous", "& : ", nil},
    ] of Tuple(String, String, String?)
    input_shapes = [
      {"zero", [] of String},
      {"one-int32", ["Int32"]},
      {"one-generic", ["T"]},
      {"two", ["Int32", "T"]},
      {"three", ["Int32", "T", "String"]},
    ] of Tuple(String, Array(String))
    outputs = [
      {"omitted", nil},
      {"explicit-nil", "Nil"},
      {"explicit-generic", "T"},
    ] of Tuple(String, String?)

    row_index = 0
    formals.each do |formal_label, formal_source, formal_name|
      input_shapes.each do |input_label, expected_inputs|
        outputs.each do |output_label, expected_output|
          label = "#{formal_label}-#{input_label}-#{output_label}"
          method_name = "method_#{row_index}"
          proc_source = expected_inputs.empty? ? "->" : "#{expected_inputs.join(", ")} ->"
          proc_source += " #{expected_output}" if expected_output
          source = "class CallbackHost\n def #{method_name}(#{formal_source}#{proc_source}) : Nil\n  callback\n end\nend\n"
          tree = typed_method_block_parameter_tree(source, "omitted-output-#{label}")

          method = tree.nodes.find { |node| node.kind.method_def? && node.name == method_name }.not_nil!
          method.children.size.should eq(2)
          signature = tree.resolve(method.children.first)
          signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
          signature_children = signature.children.map { |ref| tree.resolve(ref) }
          formal = signature_children.find(&.kind.method_block_parameter?).not_nil!
          formal.name.should eq(formal_name)
          typed_method_block_parameter_source(tree, formal.span).should eq("#{formal_source}#{proc_source}")
          if formal_name
            formal.name_span.should_not be_nil
            typed_method_block_parameter_source(tree, formal.name_span.not_nil!).should eq(formal_name)
          else
            formal.name_span.should be_nil
          end

          proc_type = tree.resolve(formal.children.first)
          proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
          typed_method_block_parameter_source(tree, proc_type.header_span.not_nil!).should eq("->")
          inputs = tree.resolve(proc_type.children.first)
          inputs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcTypeInputs)
          input_texts = inputs.children.map { |ref| typed_method_block_parameter_source(tree, tree.resolve(ref).span) }
          input_texts.should eq(expected_inputs)
          if expected_inputs.empty?
            inputs.children.should be_empty
            inputs.span.start_byte.should eq(proc_type.header_span.not_nil!.start_byte)
            inputs.span.end_byte.should eq(proc_type.header_span.not_nil!.start_byte)
          else
            typed_method_block_parameter_source(tree, inputs.span).should eq(expected_inputs.join(", "))
          end

          if expected_output
            proc_type.children.size.should eq(2)
            output = tree.resolve(proc_type.children.last)
            typed_method_block_parameter_source(tree, output.span).should eq(expected_output)
          else
            proc_type.children.size.should eq(1)
          end

          signature_children.last.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
          typed_method_block_parameter_source(tree, signature_children.last.span).should eq("Nil")
          body_offset = source.rindex("callback").not_nil!.to_i64
          body_reference = tree.nodes.find { |node| node.span.start_byte == body_offset }.not_nil!
          if formal_name
            body_reference.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
            body_reference.name.should eq(formal_name)
          else
            body_reference.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
            body_reference.name.should eq("callback")
            body_reference.call_form.should eq(AdamasV2::CallForm::Implicit)
          end
          row_index += 1
        end
      end
    end
  end

  it "keeps a zero-input omitted Proc span anchored at its arrow before the method result" do
    source = "class CallbackHost\n def invoke(&callback :  ->) : Nil\n  callback\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "zero-input-omitted-output-span")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "invoke" }.not_nil!
    signature = tree.resolve(method.children.first)
    formal = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_block_parameter?).not_nil!
    proc_type = tree.resolve(formal.children.first)
    inputs = tree.resolve(proc_type.children.first)
    method_result = tree.resolve(signature.children.last)
    arrow = proc_type.header_span.not_nil!

    inputs.children.should be_empty
    inputs.span.start_byte.should eq(arrow.start_byte)
    inputs.span.end_byte.should eq(arrow.start_byte)
    proc_type.children.size.should eq(1)
    proc_type.span.end_byte.should eq(arrow.end_byte)
    typed_method_block_parameter_source(tree, method_result.span).should eq("Nil")

    stolen_proc_span = AdamasV2::SourceSpan.new(tree.revision, proc_type.span.start_byte, method_result.span.end_byte)
    stolen_formal_span = AdamasV2::SourceSpan.new(tree.revision, formal.span.start_byte, method_result.span.end_byte)
    stolen_proc_type = typed_method_block_parameter_copy(proc_type, span: stolen_proc_span)
    error = expect_raises(ArgumentError) do
      AdamasV2.typed_method_block_parameter_validate_proc_type_shape_for_spec!(
        tree.revision,
        stolen_proc_type,
        proc_type.children.map { |ref| tree.resolve(ref) },
      )
    end
    error.message.not_nil!.should eq("ProcType requires ordered common-type inputs, an exact arrow, and an optional common-type or WildcardType output")

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "zero-input-omitted-output-steals-result") do |node|
        if node.ref == formal.ref
          typed_method_block_parameter_copy(node, span: stolen_formal_span)
        elsif node.ref == proc_type.ref
          typed_method_block_parameter_copy(node, span: stolen_proc_span)
        else
          node
        end
      end
    end
  end

  it "keeps the formal scoped to its method under Module and Struct owners" do
    owners = [
      {"module", "module CallbackHost\n", "end\n"},
      {"struct", "struct CallbackHost\n", "end\n"},
    ]

    owners.each do |label, opening, closing|
      source = String.build do |io|
        io << opening
        io << " def invoke(&callback : -> NodeRef) : Int32\n  callback\n end\n"
        io << " def sibling : Int32\n  callback\n end\n"
        io << closing
      end
      tree = typed_method_block_parameter_tree(source, "#{label}-owner-scope")
      tree.nodes.count(&.kind.method_block_parameter?).should eq(1)
      bound_use = tree.nodes.find { |node| node.kind.var? && node.name == "callback" }
      bound_use.should_not be_nil
      unbound_use = tree.nodes.find do |node|
        node.kind.call? && node.name == "callback" && node.call_form == AdamasV2::CallForm::Implicit
      end
      unbound_use.should_not be_nil
    end
  end

  it "keeps parser forms outside the measured named Proc subset unsupported" do
    sources = [
      {"untyped-default", "class CallbackHost\n def run(&callback = nil) : Int32\n  1\n end\nend\n"},
      {"spaced-marker", "class CallbackHost\n def run(& callback : -> NodeRef) : Int32\n  1\n end\nend\n"},
      {"default", "class CallbackHost\n def run(&callback : -> NodeRef = nil) : Int32\n  1\n end\nend\n"},
      {"top-level-function-route", "def run(&callback : -> NodeRef) : Int32\n 1\nend\n"},
    ]

    sources.each do |label, source|
      typed_method_block_parameter_unsupported(source, label)
    end
  end

  it "keeps a bare common type restriction as the formal's direct type child" do
    arrow_source = "class CallbackHost\n def run(&callback : -> NodeRef) : Int32\n  callback\n end\nend\n"
    arrow_tree = typed_method_block_parameter_tree(arrow_source, "arrow-formal-kind-control")
    arrow_formal = arrow_tree.nodes.find(&.kind.method_block_parameter?).not_nil!
    arrow_tree.resolve(arrow_formal.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)

    fixtures = [
      {
        "named-path",
        "class CallbackHost\n def run(&callback : NodeRef) : Int32\n  callback\n end\nend\n",
        "callback",
        "NodeRef",
        AdamasV2::SyntaxNodeKind::Path,
      },
      {
        "anonymous-generic-proc",
        "class CallbackHost\n def run(& : Proc(Array(Int32), String?)) : Int32\n  callback\n end\nend\n",
        nil,
        "Proc(Array(Int32), String?)",
        AdamasV2::SyntaxNodeKind::GenericType,
      },
      {
        "direct-self-path",
        "class CallbackHost\n def self.valid?(signature : NodeRef, &node_for : CallbackAlias) : Bool\n  node_for.call(signature)\n end\nend\n",
        "node_for",
        "CallbackAlias",
        AdamasV2::SyntaxNodeKind::Path,
      },
      {
        "protected-self-path",
        "class CallbackHost\n protected def self.valid?(&node_for : NodeRef) : Bool\n  node_for\n end\nend\n",
        "node_for",
        "NodeRef",
        AdamasV2::SyntaxNodeKind::Path,
      },
      {
        "module-private-self-path",
        "module CallbackModule\n private def self.valid?(&callback : CallbackAlias) : Bool\n  callback\n end\nend\n",
        "callback",
        "CallbackAlias",
        AdamasV2::SyntaxNodeKind::Path,
      },
      {
        "receiver-free-self",
        "class CallbackHost\n def run(&callback : self) : Int32\n  callback\n end\nend\n",
        "callback",
        "self",
        AdamasV2::SyntaxNodeKind::SelfType,
      },
    ] of Tuple(String, String, String?, String, AdamasV2::SyntaxNodeKind)

    fixtures.each do |label, source, formal_name, expected_type, expected_kind|
      tree = typed_method_block_parameter_tree(source, "bare-type-#{label}")
      formal = tree.nodes.find(&.kind.method_block_parameter?).not_nil!
      formal.name.should eq(formal_name)
      formal.children.size.should eq(1)
      formal.header_span.should_not be_nil
      typed_method_block_parameter_source(tree, formal.header_span.not_nil!).should eq("&")
      restriction = tree.resolve(formal.children.first)
      restriction.kind.should eq(expected_kind)
      typed_method_block_parameter_type_shape(tree, restriction).should eq(expected_type)
      typed_method_block_parameter_source(tree, restriction.span).should eq(expected_type)
      formal.span.end_byte.should eq(restriction.span.end_byte)
      typed_method_block_parameter_source(tree, formal.span).should eq(
        formal_name ? "&#{formal_name} : #{expected_type}" : "& : #{expected_type}"
      )

      body_name = formal_name || "callback"
      body_offset = source.rindex(body_name).not_nil!.to_i64
      body_reference = tree.nodes.find { |node| node.span.start_byte == body_offset }.not_nil!
      if formal_name
        body_reference.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
        body_reference.name.should eq(formal_name)
      else
        body_reference.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
        body_reference.call_form.should eq(AdamasV2::CallForm::Implicit)
        tree.nodes.any? { |node| node.kind.var? && node.name == body_name }.should be_false
      end

      if label == "direct-self-path" || label == "protected-self-path" || label == "module-private-self-path"
        method = tree.nodes.find(&.kind.method_def?).not_nil!
        tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
      end
      if label == "protected-self-path"
        tree.nodes.find(&.kind.visibility_modifier?).not_nil!.visibility.should eq(AdamasV2::DeclarationVisibility::Protected)
      elsif label == "module-private-self-path"
        tree.nodes.any?(&.kind.module_def?).should be_true
        tree.nodes.find(&.kind.visibility_modifier?).not_nil!.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
      end
    end
  end

  it "binds a prior formal inside a bare TypeOf restriction and rejects a forged call" do
    source = "class CallbackHost\n def run(signature : Int32, &node_for : typeof(signature)) : Int32\n  node_for.call(signature)\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "bare-typeof-bound-formal")
    identity = SyntaxTreeMutationHelpers.rebase_reachable(tree, "bare-typeof-valid-rebase") { |node| node }
    identity.node_count.should eq(tree.node_count)

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    signature = tree.resolve(method.children.first)
    parameters = signature.children.map { |ref| tree.resolve(ref) }
    ordinary = parameters.find { |node| node.kind.method_parameter? && node.name == "signature" }.not_nil!
    formal = parameters.find(&.kind.method_block_parameter?).not_nil!
    formal.children.size.should eq(1)
    type_of = tree.resolve(formal.children.first)
    type_of.kind.should eq(AdamasV2::SyntaxNodeKind::TypeOf)
    typed_method_block_parameter_type_shape(tree, type_of).should eq("typeof(signature)")
    operand = tree.resolve(type_of.children.first)
    operand.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    operand.name.should eq("signature")
    operand.span.start_byte.should eq(source.index("typeof(signature)").not_nil!.to_i64 + "typeof(".bytesize)
    operand.span.end_byte.should eq(operand.span.start_byte + "signature".bytesize)
    ordinary.span.end_byte.should be < operand.span.start_byte
    typed_method_block_parameter_source(tree, formal.span).should eq("&node_for : typeof(signature)")

    callback_offset = source.rindex("node_for").not_nil!.to_i64
    callback_use = tree.nodes.find { |node| node.span.start_byte == callback_offset }.not_nil!
    callback_use.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    callback_use.name.should eq("node_for")

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "bare-typeof-bound-call-forgery") do |node|
        node.ref == operand.ref ? typed_method_block_parameter_as_implicit_call(node) : node
      end
    end
    error.message.should eq("Method signature binding: implicit Call for bound local signature must be a Var")
  end

  it "admits an anonymous zero-input Proc formal without inventing a body binding" do
    source = "class CallbackHost\n def invoke(& : -> Int32) : Int32\n  callback\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "anonymous-zero-input-formal")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "invoke" }.not_nil!
    signature = tree.resolve(method.children.first)
    formal = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_block_parameter?).not_nil!

    formal.name.should be_nil
    formal.name_span.should be_nil
    formal.header_span.should_not be_nil
    typed_method_block_parameter_source(tree, formal.header_span.not_nil!).should eq("&")
    typed_method_block_parameter_source(tree, formal.span).should eq("& : -> Int32")

    proc_type = tree.resolve(formal.children.first)
    proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
    inputs = tree.resolve(proc_type.children.first)
    inputs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcTypeInputs)
    inputs.children.should be_empty
    typed_method_block_parameter_source(tree, proc_type.header_span.not_nil!).should eq("->")
    typed_method_block_parameter_source(tree, tree.resolve(proc_type.children.last).span).should eq("Int32")

    callback_offset = source.rindex("callback").not_nil!.to_i64
    body_reference = tree.nodes.find { |node| node.span.start_byte == callback_offset }.not_nil!
    body_reference.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    body_reference.call_form.should eq(AdamasV2::CallForm::Implicit)
    tree.nodes.count { |node| node.kind.var? && node.name == "callback" }.should eq(0)
  end

  it "admits a bare anonymous method block formal without type metadata or body binding" do
    source = "class Synchronizer\n def synchronize(&) : Nil\n  callback\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "bare-anonymous-method-block-formal")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "synchronize" }.not_nil!
    signature = tree.resolve(method.children.first)
    formal = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_block_parameter?).not_nil!
    marker = source.index('&').not_nil!.to_i64

    formal.name.should be_nil
    formal.name_span.should be_nil
    formal.value.should be_nil
    formal.children.should be_empty
    header_span = formal.header_span.not_nil!
    header_span.validate_for!(tree.revision)
    header_span.start_byte.should eq(marker)
    header_span.end_byte.should eq(marker + 1)
    formal.span.start_byte.should eq(marker)
    formal.span.end_byte.should eq(marker + 1)
    signature.children.first.should eq(formal.ref)

    callback_offset = source.rindex("callback").not_nil!.to_i64
    body_reference = tree.nodes.find { |node| node.span.start_byte == callback_offset }.not_nil!
    body_reference.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    body_reference.call_form.should eq(AdamasV2::CallForm::Implicit)
    tree.nodes.count { |node| node.kind.var? && node.name == "callback" }.should eq(0)
  end

  it "preserves typed Proc inputs on an anonymous formal and keeps named bindings unchanged" do
    source = "class CallbackHost\n def invoke(& : Int32 -> Bool) : Int32\n  callback\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "anonymous-typed-input-formal")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "invoke" }.not_nil!
    signature = tree.resolve(method.children.first)
    formal = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_block_parameter?).not_nil!

    formal.name.should be_nil
    formal.name_span.should be_nil
    typed_method_block_parameter_source(tree, formal.span).should eq("& : Int32 -> Bool")
    proc_type = tree.resolve(formal.children.first)
    inputs = tree.resolve(proc_type.children.first)
    inputs.children.size.should eq(1)
    typed_method_block_parameter_source(tree, tree.resolve(inputs.children.first).span).should eq("Int32")
    typed_method_block_parameter_source(tree, tree.resolve(proc_type.children.last).span).should eq("Bool")

    callback_offset = source.rindex("callback").not_nil!.to_i64
    body_reference = tree.nodes.find { |node| node.span.start_byte == callback_offset }.not_nil!
    body_reference.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    body_reference.call_form.should eq(AdamasV2::CallForm::Implicit)
    tree.nodes.count { |node| node.kind.var? && node.name == "callback" }.should eq(0)

    named_source = "class CallbackHost\n def invoke(&callback : -> Int32) : Int32\n  callback\n end\nend\n"
    named_tree = typed_method_block_parameter_tree(named_source, "named-control-after-anonymous")
    named_formal = named_tree.nodes.find(&.kind.method_block_parameter?).not_nil!
    named_formal.name.should eq("callback")
    named_formal.name_span.should_not be_nil
    named_body_offset = named_source.rindex("callback").not_nil!.to_i64
    named_body_reference = named_tree.nodes.find { |node| node.span.start_byte == named_body_offset }.not_nil!
    named_body_reference.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  end

  it "keeps a wildcard output in the exact Proc output slot" do
    source = "class Lockable\n def synchronize(& : -> _)\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "anonymous-wildcard-output")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "synchronize" }.not_nil!
    signature = tree.resolve(method.children.first)
    formal = signature.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_block_parameter?).not_nil!
    proc_type = tree.resolve(formal.children.first)
    inputs = tree.resolve(proc_type.children.first)
    output = tree.resolve(proc_type.children.last)

    formal.name.should be_nil
    formal.name_span.should be_nil
    inputs.children.should be_empty
    output.kind.should eq(AdamasV2::SyntaxNodeKind::WildcardType)
    output.span.end_byte.should eq(output.span.start_byte + 1)
    typed_method_block_parameter_source(tree, output.span).should eq("_")
  end

  it "admits wildcard Proc outputs for named and anonymous formals with zero or more inputs" do
    fixtures = [
      {"named-zero", "&callback : -> _", "callback", [] of String},
      {"anonymous-zero", "& : -> _", nil, [] of String},
      {"named-one", "&callback : String -> _", "callback", ["String"]},
      {"anonymous-one", "& : String -> _", nil, ["String"]},
      {"named-multiple", "&callback : String, Bool -> _", "callback", ["String", "Bool"]},
      {"anonymous-multiple", "& : String, Bool -> _", nil, ["String", "Bool"]},
      {"self-input", "&callback : self -> _", "callback", ["self"]},
      {"recursive-input", "&callback : Array(String?) -> _", "callback", ["Array(String?)"]},
    ] of Tuple(String, String, String?, Array(String))

    fixtures.each do |label, formal_source, expected_name, expected_inputs|
      source = "class CallbackHost\n def invoke(#{formal_source}) : Int32\n  1\n end\nend\n"
      tree = typed_method_block_parameter_tree(source, "wildcard-output-#{label}")
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "invoke" }.not_nil!
      signature = tree.resolve(method.children.first)
      signature_children = signature.children.map { |ref| tree.resolve(ref) }
      formal = signature_children.first
      formal.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBlockParameter)
      formal.name.should eq(expected_name)
      if expected_name
        typed_method_block_parameter_source(tree, formal.name_span.not_nil!).should eq(expected_name)
      else
        formal.name_span.should be_nil
      end

      proc_type = tree.resolve(formal.children.first)
      proc_type.kind.should eq(AdamasV2::SyntaxNodeKind::ProcType)
      inputs = tree.resolve(proc_type.children.first)
      inputs.kind.should eq(AdamasV2::SyntaxNodeKind::ProcTypeInputs)
      inputs.children.map { |ref| typed_method_block_parameter_source(tree, tree.resolve(ref).span) }
        .should eq(expected_inputs)
      inputs.children.map { |ref| typed_method_block_parameter_type_shape(tree, tree.resolve(ref)) }
        .should eq(expected_inputs)

      output = tree.resolve(proc_type.children.last)
      output.kind.should eq(AdamasV2::SyntaxNodeKind::WildcardType)
      output.span.end_byte.should eq(output.span.start_byte + 1)
      typed_method_block_parameter_source(tree, output.span).should eq("_")
      proc_type.span.end_byte.should eq(output.span.end_byte)
      typed_method_block_parameter_source(tree, proc_type.span).should eq(formal_source.split(": ", 2).last)

      result_type = signature_children.last
      result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      typed_method_block_parameter_source(tree, result_type.span).should eq("Int32")
      result_type.span.start_byte.should be > output.span.end_byte
    end
  end

  it "admits wildcard Proc inputs and outputs while preserving source-slot ownership" do
    input_source = "class CallbackHost\n def invoke(&callback : _ -> String)\n  1\n end\nend\n"
    input_tree = typed_method_block_parameter_tree(input_source, "wildcard-proc-input")
    input_formal = input_tree.nodes.find(&.kind.method_block_parameter?).not_nil!
    input_proc = input_tree.resolve(input_formal.children.first)
    input_nodes = input_tree.resolve(input_proc.children.first).children.map { |ref| input_tree.resolve(ref) }
    input_nodes.size.should eq(1)
    input_nodes.first.kind.should eq(AdamasV2::SyntaxNodeKind::WildcardType)
    typed_method_block_parameter_source(input_tree, input_nodes.first.span).should eq("_")
    input_output = input_tree.resolve(input_proc.children.last)
    input_output.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    typed_method_block_parameter_source(input_tree, input_output.span).should eq("String")

    source = "class CallbackHost\n def invoke(&callback : String -> _) : Int32\n  1\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "wildcard-output-slot-control")
    identity = SyntaxTreeMutationHelpers.rebase_reachable(tree, "wildcard-output-slot-identity") { |node| node }
    identity.resolve(identity.root).kind.should eq(tree.resolve(tree.root).kind)

    formal = tree.nodes.find(&.kind.method_block_parameter?).not_nil!
    proc_type = tree.resolve(formal.children.first)
    inputs = tree.resolve(proc_type.children.first)
    output = tree.resolve(proc_type.children.last)
    output.kind.should eq(AdamasV2::SyntaxNodeKind::WildcardType)

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "wildcard-moved-to-proc-inputs") do |node|
        if node.ref == inputs.ref
          typed_method_block_parameter_copy(node, children: [output.ref])
        elsif node.ref == proc_type.ref
          typed_method_block_parameter_copy(node, children: [inputs.ref])
        else
          node
        end
      end
    end
  end

  it "rejects anonymous formal name and name-span mismatches" do
    source = "class Lockable\n def synchronize(& : -> _)\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "anonymous-formal-metadata")
    formal = tree.nodes.find(&.kind.method_block_parameter?).not_nil!

    {
      {"invented-name", typed_method_block_parameter_copy(formal, name: "callback")},
      {"orphan-name-span", typed_method_block_parameter_copy(formal, name_span: formal.header_span)},
    }.each do |label, forged_formal|
      error = expect_raises(ArgumentError) do
        forged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "anonymous-formal-#{label}") do |node|
          node.ref == formal.ref ? forged_formal : node
        end
        forged.node_count.should be > 0
      end
      error.message.should eq("MethodBlockParameter requires an exact named or anonymous typed Proc source shape")
    end
  end

  it "rejects forged bare-formal marker, span, name, Proc child, and revision" do
    source = "class Lockable\n def bare(&)\n end\n def typed(& : -> Int32)\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "bare-formal-forgeries")
    marker_offset = source.index('&').not_nil!.to_i64
    formal = tree.nodes.find { |node| node.kind.method_block_parameter? && node.header_span.try(&.start_byte) == marker_offset }.not_nil!
    typed_formal = tree.nodes.find { |node| node.kind.method_block_parameter? && !node.children.empty? }.not_nil!
    marker = formal.header_span.not_nil!
    foreign_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("bare-formal-foreign", "mem://bare-formal/foreign", "root"),
      source.to_slice
    )

    forgeries = [
      {"shifted-marker", typed_method_block_parameter_copy(formal, header_span: AdamasV2::SourceSpan.new(tree.revision, marker.end_byte, marker.end_byte + 1))},
      {"widened-formal-span", typed_method_block_parameter_copy(formal, span: AdamasV2::SourceSpan.new(tree.revision, marker.start_byte, marker.end_byte + 1))},
      {"invented-name", typed_method_block_parameter_copy(formal, name: "callback", name_span: marker)},
      {"Proc-child", typed_method_block_parameter_copy(formal, children: [typed_formal.children.first])},
      {"foreign-marker-revision", typed_method_block_parameter_copy(formal, header_span: AdamasV2::SourceSpan.new(foreign_revision, marker.start_byte, marker.end_byte))},
    ]

    forgeries.each do |label, forged_formal|
      expect_raises(ArgumentError) do
        forged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "bare-formal-#{label}") do |node|
          node.ref == formal.ref ? forged_formal : node
        end
        forged.node_count.should be > 0
      end
    end

    typed_marker = typed_formal.header_span.not_nil!
    typed_forgeries = [
      {"typed-proc-child-removed", typed_method_block_parameter_copy(typed_formal, children: [] of AdamasV2::NodeRef)},
      {"typed-proc-child-removed-and-span-shrunk", typed_method_block_parameter_copy(
        typed_formal,
        span: AdamasV2::SourceSpan.new(tree.revision, typed_marker.start_byte, typed_marker.end_byte),
        children: [] of AdamasV2::NodeRef,
      )},
    ]
    typed_forgeries.each do |label, forged_formal|
      expect_raises(ArgumentError) do
        forged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "bare-formal-#{label}") do |node|
          node.ref == typed_formal.ref ? forged_formal : node
        end
        forged.node_count.should be > 0
      end
    end
  end

  it "keeps a bare block formal in a receiver-free nominal method owner" do
    tree = typed_method_block_parameter_tree("class Lockable\n def synchronize(&)\n end\nend\n", "bare-formal-owner")
    nodes = tree.nodes
    formal = nodes.find(&.kind.method_block_parameter?).not_nil!
    method_signature = nodes.find(&.kind.method_signature?).not_nil!
    parent_index = typed_method_block_parameter_parent_index(tree)

    AdamasV2.typed_method_block_parameter_validate_ownership_for_spec!(tree.revision, nodes, parent_index)

    parent_index[method_signature.ref.index.to_i32] = -1
    error = expect_raises(ArgumentError) do
      AdamasV2.typed_method_block_parameter_validate_ownership_for_spec!(tree.revision, nodes, parent_index)
    end
    error.message.should eq("MethodBlockParameter requires an authenticated nominal MethodDef owner")
    method_signature.children.should contain(formal.ref)
  end

  it "rejects a named wildcard formal whose source metadata is forged" do
    source = "class Lockable\n def synchronize(& : -> _)\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "wildcard-named-owner")
    formal = tree.nodes.find(&.kind.method_block_parameter?).not_nil!
    identity = SyntaxTreeMutationHelpers.rebase_reachable(tree, "wildcard-owner-identity") { |node| node }
    identity.resolve(identity.root).kind.should eq(tree.resolve(tree.root).kind)

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "wildcard-named-source-forgery") do |node|
        node.ref == formal.ref ? typed_method_block_parameter_copy(node, name: "callback") : node
      end
    end
  end

  it "rejects malformed names, arrows, duplicates, and non-final block formals" do
    sources = [
      {"missing-name-before-arrow", "class CallbackHost\n def run(& -> NodeRef) : Int32\n  1\n end\nend\n"},
      {"missing-arrow-after-adjacent-types", "class CallbackHost\n def run(&callback : NodeRef StatementContext) : Int32\n  1\n end\nend\n"},
      {"duplicate-block", "class CallbackHost\n def run(&callback : -> NodeRef, &another : -> NodeRef) : Int32\n  1\n end\nend\n"},
      {"ordinary-name-collision", "class CallbackHost\n def run(callback : Int32, &callback : -> NodeRef) : Int32\n  1\n end\nend\n"},
      {"non-final", "class CallbackHost\n def run(&callback : -> NodeRef, value : Int32) : Int32\n  1\n end\nend\n"},
      {"bare-type-restriction-trailing-comma", "class CallbackHost\n def run(&callback : NodeRef,) : Int32\n  1\n end\nend\n"},
      {"bare-non-final", "class CallbackHost\n def run(&, value : Int32) : Int32\n  value\n end\nend\n"},
      {"bare-trailing-comma", "class CallbackHost\n def run(&,) : Int32\n  1\n end\nend\n"},
      {"bare-multiline-trailing-comma", "class CallbackHost\n def run(\n  &,\n ) : Int32\n  1\n end\nend\n"},
    ]

    sources.each do |label, source|
      typed_method_block_parameter_rejected(source, label)
    end
  end

  it "rejects forged marker spans and an empty-input span shifted into annotation whitespace" do
    source = "class CallbackHost\n def parse(&parse_index :  -> NodeRef) : Int32\n  parse_index\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "empty-input-anchor")
    formal = tree.nodes.find(&.kind.method_block_parameter?).not_nil!
    proc_type = tree.resolve(formal.children.first)
    inputs = tree.resolve(proc_type.children.first)
    arrow = proc_type.header_span.not_nil!

    forged_marker = AdamasV2::SourceSpan.new(tree.revision, formal.header_span.not_nil!.start_byte + 1, formal.header_span.not_nil!.end_byte + 1)
    expect_raises(ArgumentError) do
      forged = SyntaxTreeMutationHelpers.rebase_reachable(tree, "typed-block-forged-marker") do |node|
        node.ref == formal.ref ? typed_method_block_parameter_copy(node, header_span: forged_marker) : node
      end
      forged.node_count.should be > 0
    end

    shifted = AdamasV2::SourceSpan.new(tree.revision, arrow.start_byte - 1, arrow.start_byte - 1)
    shifted_proc = AdamasV2::SourceSpan.new(tree.revision, arrow.start_byte - 1, proc_type.span.end_byte)
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "typed-block-shifted-empty-input") do |node|
        if node.ref == inputs.ref
          typed_method_block_parameter_copy(node, span: shifted)
        elsif node.ref == proc_type.ref
          typed_method_block_parameter_copy(node, span: shifted_proc)
        else
          node
        end
      end
    end
  end

  it "rejects a ProcType arrow-only span shifted away from the source arrow" do
    source = "class CallbackHost\n def parse(&parse_index : -> NodeRef) : Int32\n  parse_index\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "forged-proc-arrow")
    formal = tree.nodes.find(&.kind.method_block_parameter?).not_nil!
    proc_type = tree.resolve(formal.children.first)
    arrow = proc_type.header_span.not_nil!
    shifted_arrow = AdamasV2::SourceSpan.new(tree.revision, arrow.start_byte + 2, arrow.end_byte + 2)

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "typed-block-forged-proc-arrow") do |node|
        node.ref == proc_type.ref ? typed_method_block_parameter_copy(node, header_span: shifted_arrow) : node
      end
    end
    error.message.should eq("ProcType requires ordered common-type inputs, an exact arrow, and an optional common-type or WildcardType output")
  end

  it "rejects a wildcard prefix cut from a longer identifier token" do
    {"_suffix", "__"}.each do |source|
      error = expect_raises(ArgumentError) do
        AdamasV2.typed_method_block_parameter_validate_wildcard_span_for_spec!(source, 0_i64, 1_i64)
      end
      error.message.should eq("WildcardType requires one exact underscore token and no metadata")
    end

    [
      {"a_", 1_i64, 2_i64},
      {"_1", 0_i64, 1_i64},
    ].each do |source, start_byte, end_byte|
      error = expect_raises(ArgumentError) do
        AdamasV2.typed_method_block_parameter_validate_wildcard_span_for_spec!(source, start_byte, end_byte)
      end
      error.message.should eq("WildcardType requires one exact underscore token and no metadata")
    end

    extent_error = expect_raises(ArgumentError) do
      AdamasV2.typed_method_block_parameter_validate_wildcard_span_for_spec!("_suffix", 0_i64, 2_i64)
    end
    extent_error.message.should eq("WildcardType requires one exact underscore token and no metadata")

    AdamasV2.typed_method_block_parameter_validate_wildcard_span_for_spec!("_", 0_i64, 1_i64)

    quoted_text_error = expect_raises(ArgumentError) do
      AdamasV2.typed_method_block_parameter_validate_wildcard_span_for_spec!("\"_\"", 1_i64, 2_i64)
    end
    quoted_text_error.message.should eq("WildcardType requires one exact underscore token and no metadata")

    metadata_error = expect_raises(ArgumentError) do
      AdamasV2.typed_method_block_parameter_validate_wildcard_span_for_spec!("_", 0_i64, 1_i64, value: "forged")
    end
    metadata_error.message.should eq("WildcardType requires one exact underscore token and no metadata")
  end

  it "rejects a typed block formal whose parent index no longer reaches its nominal method" do
    source = "class CallbackHost\n def parse(&parse_index : -> NodeRef) : Int32\n  parse_index\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "forged-method-block-owner-index")
    nodes = tree.nodes
    formal = nodes.find(&.kind.method_block_parameter?).not_nil!
    method_signature = nodes.find(&.kind.method_signature?).not_nil!
    method_signature.children.should contain(formal.ref)
    parent_index = typed_method_block_parameter_parent_index(tree)

    AdamasV2.typed_method_block_parameter_validate_ownership_for_spec!(tree.revision, nodes, parent_index)

    # Preserve every source node and child edge; corrupt only the derived
    # signature-to-method parent relation to exercise the nominal-owner guard.
    parent_index[method_signature.ref.index.to_i32] = -1
    error = expect_raises(ArgumentError) do
      AdamasV2.typed_method_block_parameter_validate_ownership_for_spec!(tree.revision, nodes, parent_index)
    end
    error.message.should eq("MethodBlockParameter requires an authenticated nominal MethodDef owner")
  end

  it "rejects missing, reordered, and foreign Proc child slots" do
    source = "class CallbackHost\n def validate(&check : StatementContext, NodeRef -> NodeRef) : Int32\n  check\n end\nend\n"
    tree = typed_method_block_parameter_tree(source, "proc-child-forgeries")
    formal = tree.nodes.find(&.kind.method_block_parameter?).not_nil!
    proc_type = tree.resolve(formal.children.first)
    inputs = tree.resolve(proc_type.children.first)

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "typed-block-missing-inputs") do |node|
        if node.ref == proc_type.ref
          typed_method_block_parameter_copy(node, children: [node.children.last])
        else
          node
        end
      end
    end

    reversed_inputs = inputs.children.reverse
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "typed-block-reordered-inputs") do |node|
        node.ref == inputs.ref ? typed_method_block_parameter_copy(node, children: reversed_inputs) : node
      end
    end

    foreign_tree = typed_method_block_parameter_tree(source, "foreign-proc-child")
    foreign_inputs = foreign_tree.nodes.find(&.kind.proc_type_inputs?).not_nil!
    expect_raises(ArgumentError) do
      typed_method_block_parameter_rebuild(
        tree,
        proc_type.ref,
        typed_method_block_parameter_copy(proc_type, children: [foreign_inputs.ref, proc_type.children.last])
      )
    end
  end
end
