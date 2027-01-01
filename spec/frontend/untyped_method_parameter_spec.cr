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

private def untyped_method_parameter_root_pair(
  tree : AdamasV2::SyntaxTree,
) : Tuple(AdamasV2::SyntaxNode, AdamasV2::SyntaxNode)
  root = tree.resolve(tree.root)
  root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
  root.children.size.should eq(2)
  definition = tree.resolve(root.children.first)
  call = tree.resolve(root.children.last)
  (definition.span.start_byte < call.span.start_byte).should be_true
  (definition.span.end_byte <= call.span.start_byte).should be_true
  {definition, call}
end

private def untyped_method_parameter_assert_reachable(tree : AdamasV2::SyntaxTree) : Nil
  pending = [tree.root]
  reachable = [] of AdamasV2::NodeRef
  until pending.empty?
    ref = pending.pop
    next if reachable.includes?(ref)
    reachable << ref
    pending.concat(tree.resolve(ref).children.compact_map { |child| child })
  end
  reachable.size.should eq(tree.nodes.size), "definition parsing must not leave projected nodes unreachable"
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

describe "parenthesized untyped method parameters" do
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

  it "admits a multiline signature with a later untyped parameter" do
    source = "class Box\n  def f(first : Int32,\n        second)\n    second\n  end\nend\n"
    result = untyped_method_parameter_result(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    parameters = untyped_method_parameter_nodes(result.tree.not_nil!)
    parameters.map { |node| {node.name, node.children.size} }.should eq([{"first", 1}, {"second", 0}])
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

  it "admits the measured ordinary untyped root definition profile" do
    source = "def add(x, y)\n  x + y\nend\n\nadd(1, 2)\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    root.children.size.should eq(2)

    method = tree.resolve(root.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.name.should eq("add")
    untyped_method_parameter_text(result, method.name_span.not_nil!).should eq("add")
    untyped_method_parameter_text(result, method.span).should eq("def add(x, y)\n  x + y\nend")

    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    parameters = signature.children.compact_map do |ref|
      parameter = tree.resolve(ref)
      parameter if parameter.kind.method_parameter?
    end
    parameters.map(&.name).should eq(["x", "y"])
    parameters.each do |parameter|
      parameter.children.should be_empty
      parameter.name_span.not_nil!.validate_for!(result.revision)
      untyped_method_parameter_text(result, parameter.name_span.not_nil!).should eq(parameter.name)
    end

    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    body_variables = tree.nodes.select do |node|
      node.kind.var? && node.span.start_byte >= body.span.start_byte && node.span.end_byte <= body.span.end_byte
    end.sort_by(&.span.start_byte)
    body_variables.map(&.name).should eq(["x", "y"])

    trailing_call = tree.resolve(root.children.last)
    trailing_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    trailing_call.name.should eq("add")
    trailing_call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    trailing_call.children.size.should eq(2)

    pending = [tree.root]
    reachable = [] of AdamasV2::NodeRef
    until pending.empty?
      ref = pending.pop
      next if reachable.includes?(ref)
      reachable << ref
      pending.concat(tree.resolve(ref).children.compact_map { |child| child })
    end
    reachable.size.should eq(tree.nodes.size), "shared definition parsing must not leave unreachable projected parameter parts"
  end

  it "admits an empty parenthesized untyped root definition with a zero-argument call" do
    source = "def answer()\n  42\nend\n\nanswer()\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    untyped_method_parameter_assert_reachable(tree)
    method, call = untyped_method_parameter_root_pair(tree)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.name.should eq("answer")
    untyped_method_parameter_text(result, method.name_span.not_nil!).should eq("answer")
    untyped_method_parameter_text(result, method.span).should eq("def answer()\n  42\nend")

    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.should be_empty
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    body_value = tree.resolve(body.children.first)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    body_value.value.should eq("42")

    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("answer")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.name_span.not_nil!.validate_for!(result.revision)
    untyped_method_parameter_text(result, call.name_span.not_nil!).should eq("answer")
    untyped_method_parameter_text(result, call.span).should eq("answer()")
    call.children.should be_empty
  end

  it "admits one required untyped root parameter and binds it through the body" do
    source = "def answer(value)\n  value\nend\n\nanswer(1)\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    untyped_method_parameter_assert_reachable(tree)
    method, call = untyped_method_parameter_root_pair(tree)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.name.should eq("answer")
    untyped_method_parameter_text(result, method.span).should eq("def answer(value)\n  value\nend")
    parameters = untyped_method_parameter_nodes(tree, "answer")
    parameters.map(&.name).should eq(["value"])
    parameter = parameters.first
    parameter.children.should be_empty
    parameter.name_span.not_nil!.validate_for!(result.revision)
    untyped_method_parameter_text(result, parameter.span).should eq("value")
    untyped_method_parameter_text(result, parameter.name_span.not_nil!).should eq("value")

    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    body_value = tree.resolve(body.children.first)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_value.name.should eq("value")
    untyped_method_parameter_text(result, body_value.span).should eq("value")

    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.name_span.not_nil!.validate_for!(result.revision)
    untyped_method_parameter_text(result, call.name_span.not_nil!).should eq("answer")
    untyped_method_parameter_text(result, call.span).should eq("answer(1)")
    call.children.size.should eq(1)
    argument = tree.resolve(call.children.first)
    argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    argument.value.should eq("1")
    argument.span.validate_for!(result.revision)
    untyped_method_parameter_text(result, argument.span).should eq("1")
  end

  it "preserves source order for three required untyped root parameters and call arguments" do
    source = "def answer(first, second, third)\n  first + second + third\nend\n\nanswer(1, 2, 3)\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    untyped_method_parameter_assert_reachable(tree)
    method, call = untyped_method_parameter_root_pair(tree)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.name.should eq("answer")
    untyped_method_parameter_text(result, method.span).should eq("def answer(first, second, third)\n  first + second + third\nend")
    parameters = untyped_method_parameter_nodes(tree, "answer")
    parameters.map(&.name).should eq(["first", "second", "third"])
    parameters.each do |parameter|
      parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
      parameter.children.should be_empty
      name_span = parameter.name_span.not_nil!
      name_span.validate_for!(result.revision)
      untyped_method_parameter_text(result, parameter.span).should eq(parameter.name)
      untyped_method_parameter_text(result, name_span).should eq(parameter.name)
    end

    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    body_variables = tree.nodes.select do |node|
      node.kind.var? && node.span.start_byte >= body.span.start_byte && node.span.end_byte <= body.span.end_byte
    end.sort_by(&.span.start_byte)
    body_variables.map(&.name).should eq(["first", "second", "third"])
    body_variables.each do |variable|
      untyped_method_parameter_text(result, variable.span).should eq(variable.name)
    end

    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.name_span.not_nil!.validate_for!(result.revision)
    untyped_method_parameter_text(result, call.name_span.not_nil!).should eq("answer")
    untyped_method_parameter_text(result, call.span).should eq("answer(1, 2, 3)")
    arguments = call.children.map { |ref| tree.resolve(ref) }
    arguments.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
    ])
    arguments.map(&.value).should eq(["1", "2", "3"])
    arguments.each do |argument|
      argument.span.validate_for!(result.revision)
      untyped_method_parameter_text(result, argument.span).should eq(argument.value)
    end
  end

  it "keeps the typed empty-parentheses root control in the FunctionDef profile" do
    source = "def answer() : Int32\n  42\nend\n\nanswer()\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    untyped_method_parameter_assert_reachable(tree)
    definition, call = untyped_method_parameter_root_pair(tree)
    definition.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
    definition.name.should eq("answer")
    untyped_method_parameter_text(result, definition.name_span.not_nil!).should eq("answer")
    untyped_method_parameter_text(result, definition.span).should eq("def answer() : Int32\n  42\nend")
    signature = tree.resolve(definition.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
    signature.children.size.should eq(1)
    result_type = tree.resolve(signature.children.first)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    result_type.path_is_absolute.should be_false
    result_type.children.size.should eq(1)
    result_type.span.validate_for!(result.revision)
    untyped_method_parameter_text(result, result_type.span).should eq("Int32")
    result_segment = tree.resolve(result_type.children.first)
    result_segment.kind.should eq(AdamasV2::SyntaxNodeKind::PathSegment)
    result_segment.children.should be_empty
    result_segment.name.not_nil!.should eq("Int32")
    result_segment.span.validate_for!(result.revision)
    untyped_method_parameter_text(result, result_segment.span).should eq("Int32")
    body = tree.resolve(definition.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionBody)
    body.children.size.should eq(1)
    body_value = tree.resolve(body.children.first)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    body_value.value.should eq("42")

    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("answer")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.name_span.not_nil!.validate_for!(result.revision)
    untyped_method_parameter_text(result, call.name_span.not_nil!).should eq("answer")
    untyped_method_parameter_text(result, call.span).should eq("answer()")
    call.children.should be_empty
  end

  it "admits the measured parameterless root definition without parentheses" do
    source = "def answer\n  42\nend\n\nanswer\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    method = tree.resolve(root.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.name.should eq("answer")
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.should be_empty
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    tree.resolve(body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    trailing_call = tree.resolve(root.children.last)
    trailing_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    trailing_call.name.should eq("answer")
    trailing_call.call_form.should eq(AdamasV2::CallForm::Implicit)
  end

  it "does not leak a root method parameter into the following expression" do
    source = "def consume(value)\n  value\nend\n\nvalue\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    method = tree.resolve(root.children.first)
    body = tree.resolve(method.children.last)
    body_value = tree.resolve(body.children.first)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_value.name.should eq("value")
    trailing_value = tree.resolve(root.children.last)
    trailing_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    trailing_value.name.should eq("value")
    trailing_value.call_form.should eq(AdamasV2::CallForm::Implicit)
  end

  it "admits a typed root default while preserving the source-owned MethodDef shape" do
    source = "def increment(x : Int32 = 1) : Int32\n  x + 1\nend\n\nincrement\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    untyped_method_parameter_assert_reachable(tree)
    definition, call = untyped_method_parameter_root_pair(tree)
    definition.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    definition.name.should eq("increment")
    definition.children.size.should eq(2)
    untyped_method_parameter_text(result, definition.span).should eq("def increment(x : Int32 = 1) : Int32\n  x + 1\nend")
    signature = tree.resolve(definition.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(2)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("x")
    parameter.children.size.should eq(2)
    restriction = tree.resolve(parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    untyped_method_parameter_text(result, restriction.span).should eq("Int32")
    default = tree.resolve(parameter.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    default.children.size.should eq(1)
    default_value = tree.resolve(default.children.first)
    default_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    default_value.value.should eq("1")
    untyped_method_parameter_text(result, default.span).should eq("= 1")
    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    untyped_method_parameter_text(result, result_type.span).should eq("Int32")
    body = tree.resolve(definition.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("increment")
  end

  it "admits an unparenthesized zero-parameter root definition without a result restriction" do
    source = "def answer\n  42\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "answer" }.not_nil!
    method.children.size.should eq(2)
    untyped_method_parameter_text(result, method.span).should eq(source.chomp)
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.should be_empty
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    value = tree.resolve(body.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    value.value.should eq("42")
    untyped_method_parameter_text(result, value.span).should eq("42")
  end

  it "keeps root self receivers outside this slice" do
    source = "def self.answer : Int32\n  42\nend\n\nself.answer\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "publishes no tree for the measured invalid root-definition boundaries" do
    {
      {"unparenthesized-parameters", "def add x, y\n  x + y\nend\n\nadd 1, 2\n"},
      {"nested-definition", "def outer\n  def inner\n    2\n  end\n  inner\nend\n\nouter\n"},
      {"missing-end", "def answer(x : Int32) : Int32\n  x\n"},
      {"malformed-delimiter", "def add(x : Int32, y : Int32] : Int32\n  x + y\nend\n"},
    }.each do |label, source|
      result = untyped_method_parameter_result(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
    end
  end

  it "projects a source-owned untyped parameter under a self receiver" do
    source = "class Box\n  def self.f(value)\n    value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = untyped_method_parameter_method(tree)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(method.children[1])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    parameter.children.should be_empty
    untyped_method_parameter_text(result, parameter.name_span.not_nil!).should eq("value")
    body_value = untyped_method_parameter_body_value(tree)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_value.name.should eq("value")
  end

  it "admits an untyped instance-variable parameter without a restriction child" do
    source = "class Box\n  def f(@value)\n    @value\n  end\nend\n"
    result = untyped_method_parameter_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    parameter = result.tree.not_nil!.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    parameter.name.should eq("value")
    parameter.children.should be_empty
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
