require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def untyped_method_parameter_result(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("untyped-method-parameter", "mem://untyped-method-parameter/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def untyped_method_parameter_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def untyped_method_parameter_method(tree : AdamasV2::SyntaxTree, name : String = "f") : AdamasV2::SyntaxNode
  tree.nodes.find { |node| node.kind.method_def? && node.name == name }.not_nil!
end

private def untyped_method_parameter_signature(tree : AdamasV2::SyntaxTree, name : String = "f") : AdamasV2::SyntaxNode
  method = untyped_method_parameter_method(tree, name)
  tree.resolve(method.children.first)
end

private def untyped_method_parameter_nodes(tree : AdamasV2::SyntaxTree, name : String = "f") : Array(AdamasV2::SyntaxNode)
  untyped_method_parameter_signature(tree, name).children.compact_map do |ref|
    parameter = tree.resolve(ref)
    parameter if parameter.kind.method_parameter?
  end
end

private def untyped_method_parameter_body_value(tree : AdamasV2::SyntaxTree, name : String = "f") : AdamasV2::SyntaxNode
  method = untyped_method_parameter_method(tree, name)
  body = tree.resolve(method.children.last)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
  body.children.size.should eq(1)
  tree.resolve(body.children.first)
end

private def untyped_method_parameter_default(tree : AdamasV2::SyntaxTree, parameter : AdamasV2::SyntaxNode) : AdamasV2::SyntaxNode
  default_ref = parameter.children.find { |ref| tree.resolve(ref).kind.parameter_default? }.not_nil!
  tree.resolve(default_ref)
end

private def untyped_method_parameter_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  mutate : Proc(AdamasV2::SyntaxNode, AdamasV2::SyntaxNode),
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| mutate.call(node) }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def untyped_method_parameter_clone(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef),
  span : AdamasV2::SourceSpan,
  name_span : AdamasV2::SourceSpan?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    node.name,
    node.value,
    children,
    node.call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal
  )
end

describe "parenthesized untyped nominal method parameters" do
  it "admits an ordinary parameter and binds its name in the method body" do
    source = "class Box\n  def f(value)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = untyped_method_parameter_method(tree)
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)

    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    parameter.children.should be_empty
    parameter.name_span.not_nil!.start_byte.should eq(18_i64)
    parameter.name_span.not_nil!.end_byte.should eq(23_i64)
    name_span = parameter.name_span.not_nil!
    parameter.span.start_byte.should eq(name_span.start_byte)
    parameter.span.end_byte.should eq(name_span.end_byte)
    parameter.span.validate_for!(result.revision)
    untyped_method_parameter_text(result, parameter.span).should eq("value")

    body_value = untyped_method_parameter_body_value(tree)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_value.name.should eq("value")
  end

  it "classifies a multiline signature with a later untyped parameter as unsupported" do
    source = "class Box\n  def f(first : Int32,\n        second)\n    second\n  end\nend\n"
    result = untyped_method_parameter_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    result.tree.should be_nil
  end

  it "admits typed-only multiline signatures in the parenthesized header corridor" do
    source = "class Box\n  def f(first : Int32,\n        second : Int32)\n    second\n  end\nend\n"
    result = untyped_method_parameter_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    parameters = untyped_method_parameter_nodes(result.tree.not_nil!)
    parameters.map(&.name).should eq(["first", "second"])
  end

  it "retains rejection for a missing parameter-default expression" do
    source = "class Box\n  def f(value =)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedExpression)
    result.tree.should be_nil
  end

  it "restores parameter bindings between nominal methods" do
    source = "class Box\n  def first(value)\n    value\n  end\n  def second\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    first_body_value = untyped_method_parameter_body_value(tree, "first")
    first_body_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    first_body_value.name.should eq("value")

    second_body_value = untyped_method_parameter_body_value(tree, "second")
    second_body_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    second_body_value.name.should eq("value")
    second_body_value.call_form.should eq(AdamasV2::CallForm::Implicit)
    second_body_value.children.should be_empty
  end

  it "admits an untyped same-line default as a ParameterDefault child" do
    source = "class Box\n  def f(value = 1)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    parameter = untyped_method_parameter_nodes(tree).first
    parameter.name.should eq("value")
    parameter.children.size.should eq(1)
    wrapper = untyped_method_parameter_default(tree, parameter)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    wrapper.children.size.should eq(1)
    untyped_method_parameter_text(result, parameter.span).should eq("value = 1")
    untyped_method_parameter_text(result, wrapper.span).should eq("= 1")
    value = tree.resolve(wrapper.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    untyped_method_parameter_text(result, value.span).should eq("1")
    untyped_method_parameter_body_value(tree).name.should eq("value")
  end

  it "keeps typed and untyped parameters and defaults in source order" do
    source = "class Box\n  def f(first : Int32, second, third = 1, fourth : Int32 = 2)\n    fourth\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    parameters = untyped_method_parameter_nodes(tree)
    parameters.size.should eq(4)
    parameters.map(&.name).should eq(["first", "second", "third", "fourth"])
    parameters[0].children.size.should eq(1)
    tree.resolve(parameters[0].children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    parameters[1].children.should be_empty
    parameters[2].children.size.should eq(1)
    parameters[2].children.first.should eq(untyped_method_parameter_default(tree, parameters[2]).ref)
    parameters[3].children.size.should eq(2)
    tree.resolve(parameters[3].children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    parameters[3].children[1].should eq(untyped_method_parameter_default(tree, parameters[3]).ref)
    untyped_method_parameter_text(result, untyped_method_parameter_default(tree, parameters[2]).span).should eq("= 1")
    untyped_method_parameter_text(result, untyped_method_parameter_default(tree, parameters[3]).span).should eq("= 2")
    untyped_method_parameter_body_value(tree).name.should eq("fourth")
  end

  it "does not bind a parameter name while parsing its own default" do
    source = "class Box\n  def f(value = value)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    parameter = untyped_method_parameter_nodes(tree).first
    default_value = tree.resolve(untyped_method_parameter_default(tree, parameter).children.first)
    default_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    default_value.name.should eq("value")
    default_value.children.should be_empty
    body_value = untyped_method_parameter_body_value(tree)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_value.name.should eq("value")
  end

  it "binds an earlier untyped parameter for a later default" do
    source = "class Box\n  def f(first, second = first)\n    second\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    parameters = untyped_method_parameter_nodes(tree)
    parameters.size.should eq(2)
    parameters[0].children.should be_empty
    later_default = tree.resolve(untyped_method_parameter_default(tree, parameters[1]).children.first)
    later_default.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    later_default.name.should eq("first")
    untyped_method_parameter_body_value(tree).name.should eq("second")
  end

  it "leaves a later parameter as a call in an earlier default" do
    source = "class Box\n  def f(first = later, later = 1)\n    first\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    parameters = untyped_method_parameter_nodes(tree)
    parameters.size.should eq(2)
    earlier_default = tree.resolve(untyped_method_parameter_default(tree, parameters[0]).children.first)
    earlier_default.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    earlier_default.name.should eq("later")
    later_default = tree.resolve(untyped_method_parameter_default(tree, parameters[1]).children.first)
    later_default.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    untyped_method_parameter_body_value(tree).name.should eq("first")
  end

  it "does not import an enclosing local into the method-header default scope" do
    source = "outer = 9\nclass Box\n  def f(value = outer)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    tree.nodes.any? { |node| node.kind.var? && node.name == "outer" }.should be_true
    parameter = untyped_method_parameter_nodes(tree).first
    default_value = tree.resolve(untyped_method_parameter_default(tree, parameter).children.first)
    default_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    default_value.name.should eq("outer")
    untyped_method_parameter_body_value(tree).name.should eq("value")
  end

  it "preserves existing typed required parameters" do
    source = "class Box\n  def f(value : Int32)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)

    tree = result.tree.not_nil!
    parameter = untyped_method_parameter_nodes(tree).first
    parameter.name.should eq("value")
    parameter.children.size.should eq(1)
    restriction = tree.resolve(parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    untyped_method_parameter_text(result, restriction.span).should eq("Int32")
    untyped_method_parameter_body_value(tree).name.should eq("value")
  end

  it "preserves existing typed defaults" do
    source = "class Box\n  def f(value : Int32 = 1)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)

    tree = result.tree.not_nil!
    parameter = untyped_method_parameter_nodes(tree).first
    parameter.children.size.should eq(2)
    tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    wrapper = untyped_method_parameter_default(tree, parameter)
    untyped_method_parameter_text(result, wrapper.span).should eq("= 1")
    untyped_method_parameter_body_value(tree).name.should eq("value")
  end

  it "preserves empty nominal signatures" do
    source = "class Box\n  def f()\n    nil\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)

    tree = result.tree.not_nil!
    untyped_method_parameter_nodes(tree).should be_empty
    untyped_method_parameter_body_value(tree).kind.should eq(AdamasV2::SyntaxNodeKind::NilLiteral)
  end

  it "preserves the typed instance-variable parameter corridor" do
    source = "class Box\n  def f(@value : Int32)\n    @value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)

    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    parameter.children.size.should eq(1)
    tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    body_value = untyped_method_parameter_body_value(tree)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    body_value.name.should eq("@value")
  end

  it "rejects duplicate untyped parameter names" do
    source = "class Box\n  def f(value, value)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
  end

  it "rejects a required parameter after an untyped default" do
    source = "class Box\n  def f(first = 1, second)\n    second\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
  end

  it "preserves rejection of a required typed parameter after a typed default" do
    source = "class Box\n  def f(first : Int32 = 1, second : Int32)\n    second\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
  end

  it "keeps top-level scalar function parameters outside this corridor" do
    source = "def f(value)\n  value\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    result.tree.should be_nil
  end

  it "keeps receiver-qualified method parameters outside this corridor" do
    source = "class Box\n  def self.f(value)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    result.tree.should be_nil
  end

  it "keeps untyped instance-variable parameters outside this corridor" do
    source = "class Box\n  def f(@value)\n    @value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    result.tree.should be_nil
  end

  it "rejects a parameter whose missing restriction would hide its source colon" do
    source = "class Box\n  def f(value : Int32)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    parameter = untyped_method_parameter_nodes(tree).first

    expect_raises(ArgumentError, "method parameters require an exact name, restriction, optional source-owned default, and source layout") do
      mutate = ->(node : AdamasV2::SyntaxNode) do
        node.ref == parameter.ref ? untyped_method_parameter_clone(node, [] of AdamasV2::NodeRef, node.span, node.name_span) : node
      end
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "missing-parameter-restriction") { |node| mutate.call(node) }
    end
  end

  it "rejects an untyped parameter with a forged name span" do
    source = "class Box\n  def f(value)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    parameter = untyped_method_parameter_nodes(tree).first
    name_span = parameter.name_span.not_nil!
    wrong_name_span = AdamasV2::SourceSpan.new(tree.revision, name_span.start_byte + 1, name_span.end_byte)

    expect_raises(ArgumentError, "method parameters require an exact name, restriction, optional source-owned default, and source layout") do
      mutate = ->(node : AdamasV2::SyntaxNode) do
        node.ref == parameter.ref ? untyped_method_parameter_clone(node, node.children, node.span, wrong_name_span) : node
      end
      untyped_method_parameter_rebuild_tree(tree, mutate)
    end
  end

  it "rejects an extra parameter child" do
    source = "class Box\n  def f(value : Int32)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    parameter = untyped_method_parameter_nodes(tree).first

    expect_raises(ArgumentError) do
      mutate = ->(node : AdamasV2::SyntaxNode) do
        children = [parameter.children.first, parameter.children.first]
        node.ref == parameter.ref ? untyped_method_parameter_clone(node, children, node.span, node.name_span) : node
      end
      untyped_method_parameter_rebuild_tree(tree, mutate)
    end
  end

  it "rejects a default wrapper as the only child of an instance-variable parameter" do
    source = "class Box\n  def f(@value : Int32 = 1)\n    @value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    wrapper_ref = parameter.children.last

    expect_raises(ArgumentError, "method parameters require an exact name, restriction, optional source-owned default, and source layout") do
      mutate = ->(node : AdamasV2::SyntaxNode) do
        node.ref == parameter.ref ? untyped_method_parameter_clone(node, [wrapper_ref], node.span, node.name_span) : node
      end
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "instance-parameter-default-only") { |node| mutate.call(node) }
    end
  end

  it "rejects default and restriction children in the wrong source order" do
    source = "class Box\n  def f(value : Int32 = 1)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    parameter = untyped_method_parameter_nodes(tree).first
    reversed_children = [parameter.children[1], parameter.children.first]

    expect_raises(ArgumentError) do
      mutate = ->(node : AdamasV2::SyntaxNode) do
        node.ref == parameter.ref ? untyped_method_parameter_clone(node, reversed_children, node.span, node.name_span) : node
      end
      untyped_method_parameter_rebuild_tree(tree, mutate)
    end
  end

  it "rejects a typed instance-variable parameter whose restriction was removed" do
    source = "class Box\n  def f(@value : Int32)\n    @value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!

    expect_raises(ArgumentError) do
      mutate = ->(node : AdamasV2::SyntaxNode) do
        node.ref == parameter.ref ? untyped_method_parameter_clone(node, [] of AdamasV2::NodeRef, node.span, node.name_span) : node
      end
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "typed-instance-restriction-removed") { |node| mutate.call(node) }
    end
  end

  it "rejects a foreign parameter child reference" do
    source = "class Box\n  def f(value)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    parameter = untyped_method_parameter_nodes(tree).first
    foreign_arena = AdamasV2::ArenaId.create(tree.revision, "foreign-untyped-parameter")
    foreign_ref = AdamasV2::NodeRef.new(foreign_arena, 0_i64)

    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
      mutate = ->(node : AdamasV2::SyntaxNode) do
        node.ref == parameter.ref ? untyped_method_parameter_clone(node, [foreign_ref], node.span, node.name_span) : node
      end
      untyped_method_parameter_rebuild_tree(tree, mutate)
    end
  end
end
