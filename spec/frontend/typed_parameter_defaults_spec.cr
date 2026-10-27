require "../spec_helper"

private def typed_parameter_default_result(source : String, budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new)
  unit = AdamasV2::SourceUnitKey.new("typed-default-spec", "mem://typed-default", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision, budget).parse
end

private def typed_parameter_default_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def typed_parameter_default_assert_nil_default(
  result : AdamasV2::ParseResult,
  tree : AdamasV2::SyntaxTree,
  parameter : AdamasV2::SyntaxNode,
  expected_parameter_text : String,
  default_start : Int64,
) : Nil
  parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
  parameter.children.size.should eq(2)
  parameter.span.validate_for!(result.revision)
  typed_parameter_default_text(result, parameter.span).should eq(expected_parameter_text)

  restriction = tree.resolve(parameter.children.first)
  restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)

  default = tree.resolve(parameter.children.last)
  default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
  default.children.size.should eq(1)
  default.span.validate_for!(result.revision)
  default.span.start_byte.should eq(default_start)
  default.span.end_byte.should eq(default_start + "= nil".bytesize)
  default_text = typed_parameter_default_text(result, default.span)
  default_text.should eq("= nil")
  default_text.includes?("\n").should be_false
  default_text.includes?("\r").should be_false

  value = tree.resolve(default.children.first)
  value.kind.should eq(AdamasV2::SyntaxNodeKind::NilLiteral)
  value.span.validate_for!(result.revision)
  typed_parameter_default_text(result, value.span).should eq("nil")
end

private def typed_parameter_default_tree_depth(tree : AdamasV2::SyntaxTree) : Int32
  depths = [] of Int32
  tree.nodes.each do |node|
    child_depth = node.children.max_of? { |child| depths[child.index.to_i32] } || 0
    depths << child_depth + 1
  end
  depths.max
end

private def typed_parameter_default_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  mutate : Proc(AdamasV2::SyntaxNode, AdamasV2::SyntaxNode),
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map do |node|
    mutate.call(node)
  end
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

describe "typed method parameter defaults" do
  it "parses a nullable instance-variable constructor parameter defaulting to nil" do
    source = <<-CRYSTAL
      class DecimalProbe
        def initialize(@value : UInt64? = nil)
        end
      end
      CRYSTAL

    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    parameter.children.size.should eq(2)
    restriction = tree.resolve(parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    default = tree.resolve(parameter.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    default.children.size.should eq(1)
    value = tree.resolve(default.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NilLiteral)
    typed_parameter_default_text(result, default.span).should eq("= nil")
    typed_parameter_default_text(result, value.span).should eq("nil")
  end

  it "parses an instance-variable constructor parameter defaulting to a receiver call" do
    source = <<-CRYSTAL
      class ParserProbe
        def initialize(@budget : ParseBudget = ParseBudget.new)
        end
      end
      CRYSTAL

    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    parameter.children.size.should eq(2)
    restriction = tree.resolve(parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    default = tree.resolve(parameter.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    value = tree.resolve(default.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    value.name.should eq("new")
    value.call_form.should eq(AdamasV2::CallForm::Receiver)
    typed_parameter_default_text(result, default.span).should eq("= ParseBudget.new")
  end

  it "preserves typed method parameters without defaults" do
    source = <<-CRYSTAL
      class ValueProbe
        def value(item : Int32)
          item
        end
      end
      CRYSTAL

    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.method_parameter?).not_nil!
    parameter.children.size.should eq(1)
    parameter.name.should eq("item")
    body_var = tree.nodes.find { |node| node.kind.var? && node.name == "item" }.not_nil!
    body_var.span.start_byte.should be > parameter.span.end_byte
  end

  it "binds each parameter only after parsing its own default and binds earlier parameters for later defaults" do
    source = <<-CRYSTAL
      class BindingProbe
        def value(first : Int32 = first, second : Int32 = first)
          first
        end
      end
      CRYSTAL

    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    first = tree.nodes.find { |node| node.kind.method_parameter? && node.name == "first" }.not_nil!
    second = tree.nodes.find { |node| node.kind.method_parameter? && node.name == "second" }.not_nil!
    own_default = tree.resolve(tree.resolve(first.children[1]).children.first)
    own_default.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    own_default.call_form.should eq(AdamasV2::CallForm::Implicit)
    later_default = tree.resolve(tree.resolve(second.children[1]).children.first)
    later_default.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    later_default.name.should eq("first")
  end

  it "keeps a grouped default-local binding visible in the measured method body" do
    source = "class Probe\n  def value(item : Int32 = (other = 1)) : Int32\n    other\n  end\nend\n"
    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find { |node| node.kind.method_parameter? && node.name == "item" }.not_nil!
    default = tree.resolve(parameter.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    grouped = tree.resolve(default.children.first)
    grouped.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    typed_parameter_default_text(result, grouped.span).should eq("(other = 1)")
    grouped.children.size.should eq(1)
    default_expression = tree.resolve(grouped.children.first)
    default_expression.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    typed_parameter_default_text(result, default_expression.span).should eq("other = 1")
    default_target = tree.resolve(default_expression.children.first)
    default_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    default_target.name.should eq("other")
    typed_parameter_default_text(result, default_target.span).should eq("other")
    default_value = tree.resolve(default_expression.children.last)
    default_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    typed_parameter_default_text(result, default_value.span).should eq("1")

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "value" }.not_nil!
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    body_value = tree.resolve(body.children.first)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_value.name.should eq("other")
    typed_parameter_default_text(result, body_value.span).should eq("other")
  end

  it "keeps a default-local binding visible to a later default and the measured body" do
    source = "class Probe\n  def value(first : Int32 = other = 1, second : Int32 = other) : Int32\n    other\n  end\nend\n"
    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameters = tree.nodes.select(&.kind.method_parameter?)
    parameters.size.should eq(2)
    first_default = tree.resolve(tree.resolve(parameters[0].children.last).children.first)
    first_default.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    typed_parameter_default_text(result, first_default.span).should eq("other = 1")
    second_default = tree.resolve(tree.resolve(parameters[1].children.last).children.first)
    second_default.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    second_default.name.should eq("other")
    typed_parameter_default_text(result, second_default.span).should eq("other")

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "value" }.not_nil!
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    value_local = tree.resolve(body.children.first)
    value_local.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    value_local.name.should eq("other")
    typed_parameter_default_text(result, value_local.span).should eq("other")
  end

  it "restores the default-local binding scope after the method definition" do
    source = "class DefaultLocalRestoreProbe\n  def value(item : Int32 = other = 1)\n    other\n  end\n\n  def separate\n    other\n  end\nend\n"
    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    separate = tree.nodes.find { |node| node.kind.method_def? && node.name == "separate" }.not_nil!
    separate_body = tree.resolve(separate.children.last)
    separate_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    separate_body.children.size.should eq(1)
    separate_local = tree.resolve(separate_body.children.first)
    separate_local.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    separate_local.call_form.should eq(AdamasV2::CallForm::Implicit)
    separate_local.name.should eq("other")
    typed_parameter_default_text(result, separate_local.span).should eq("other")
  end

  it "does not import enclosing locals into the method-header default scope" do
    source = <<-CRYSTAL
      outer = 9
      class BindingProbe
        def value(item : Int32 = outer)
          item
        end
      end
      CRYSTAL

    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.method_parameter?).not_nil!
    default_value = tree.resolve(tree.resolve(parameter.children[1]).children.first)
    default_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    default_value.name.should eq("outer")
    default_value.call_form.should eq(AdamasV2::CallForm::Implicit)
  end

  it "admits self-typed defaults on named and instance-variable parameters" do
    source = <<-CRYSTAL
      class SelfProbe
        def value(item : self = nil)
          item
        end
      end
      CRYSTAL

    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.method_parameter?).not_nil!
    tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    tree.resolve(parameter.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)

    instance_variable = <<-CRYSTAL
      class SelfProbe
        def value(@item : self = nil)
          @item
        end
      end
      CRYSTAL
    instance_result = typed_parameter_default_result(instance_variable)
    instance_result.status.should eq(AdamasV2::ParseStatus::Complete), instance_result.issue.try(&.message)
    instance_tree = instance_result.tree.not_nil!
    instance_parameter = instance_tree.nodes.find(&.kind.instance_variable_parameter?).not_nil!
    instance_parameter.children.size.should eq(2)
    typed_parameter_default_text(instance_result, instance_parameter.span).should eq("@item : self = nil")
    instance_type = instance_tree.resolve(instance_parameter.children.first)
    instance_type.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    instance_type.span.validate_for!(instance_result.revision)
    typed_parameter_default_text(instance_result, instance_type.span).should eq("self")
    instance_default = instance_tree.resolve(instance_parameter.children.last)
    instance_default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    typed_parameter_default_text(instance_result, instance_default.span).should eq("= nil")
    instance_nil = instance_tree.resolve(instance_default.children.first)
    instance_nil.kind.should eq(AdamasV2::SyntaxNodeKind::NilLiteral)
    typed_parameter_default_text(instance_result, instance_nil.span).should eq("nil")
  end

  it "admits LF before the first parameter with a source-owned single-line nil default" do
    source = <<-CRYSTAL
        class NewlineBeforeFirstParameterProbe
          def initialize(
            value : Int32 = nil)
          end
        end
        CRYSTAL

    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.name.should eq("initialize")
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    parameter = tree.resolve(signature.children.first)
    typed_parameter_default_assert_nil_default(
      result, tree, parameter, "value : Int32 = nil", source.index("= nil").not_nil!.to_i64
    )
  end

  it "admits LF after a nil default before the closing parenthesis" do
    source = <<-CRYSTAL
        class NewlineAfterValueProbe
          def initialize(value : Int32 = nil
          )
          end
        end
        CRYSTAL

    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.name.should eq("initialize")
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    parameter = tree.resolve(signature.children.first)
    typed_parameter_default_assert_nil_default(
      result, tree, parameter, "value : Int32 = nil", source.index("= nil").not_nil!.to_i64
    )
  end

  it "admits ordered nil defaults after LF following the parameter comma" do
    source = <<-CRYSTAL
        class NewlineAfterCommaProbe
          def initialize(first : Int32 = nil,
            second : Int32 = nil)
          end
        end
        CRYSTAL

    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.name.should eq("initialize")
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(2)
    parameters = signature.children.map { |child| tree.resolve(child) }
    parameters.map(&.name).should eq(["first", "second"])
    first_start = source.index("= nil").not_nil!.to_i64
    second_start = source.index("second : Int32 = nil").not_nil!.to_i64 + "second : Int32 ".bytesize
    typed_parameter_default_assert_nil_default(
      result, tree, parameters[0], "first : Int32 = nil", first_start
    )
    typed_parameter_default_assert_nil_default(
      result, tree, parameters[1], "second : Int32 = nil", second_start
    )
  end

  it "keeps newline-continuation default RHS tree-free even when the body parser accepts it" do
    sources = [
      <<-CRYSTAL,
        class BooleanProbe
          def initialize(value : Bool = true &&
            false)
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class CallProbe
          def initialize(value : Int32 = Factory.build(
            1,
            2
          ))
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class GroupProbe
          def initialize(value : Bool = (true &&
            false))
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        class NewlineAfterEqualsProbe
          def initialize(value : Int32 =
            nil)
          end
        end
        CRYSTAL
    ]

    sources.each_with_index do |source, index|
      result = typed_parameter_default_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "case #{index}: #{result.issue}"
      result.tree.should be_nil
    end
  end

  it "keeps an unadmitted conditional default tree-free" do
    source = "class Probe\n  def value(item : Int32 = if true\n    1\n  else\n    2\n  end)\n  end\nend\n"
    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
  end

  it "admits bare and parenthesized super calls in typed parameter defaults" do
    [
      {"bare", "super", AdamasV2::CallForm::Implicit},
      {"parenthesized", "super()", AdamasV2::CallForm::ParenthesizedDirect},
    ].each do |label, expression_source, call_form|
      source = "class Probe\n  def value(item : Int32 = #{expression_source})\n  end\nend\n"
      result = typed_parameter_default_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      parameter = tree.nodes.find! { |node| node.kind.method_parameter? && node.name == "item" }
      default = tree.resolve(parameter.children.last)
      default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault), label
      call = tree.resolve(default.children.first)
      call.kind.should eq(AdamasV2::SyntaxNodeKind::Call), label
      call.name.should eq("super"), label
      call.call_form.should eq(call_form), label
      typed_parameter_default_text(result, call.span).should eq(expression_source), label
    end
  end

  it "admits an assignment expression in a typed parameter default" do
    source = "class Probe\n  def value(item : Int32 = other = 1)\n  end\nend\n"
    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    parameter = tree.nodes.find { |node| node.kind.method_parameter? && node.name == "item" }.not_nil!
    default = tree.resolve(parameter.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    expression = tree.resolve(default.children.first)
    expression.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    typed_parameter_default_text(result, expression.span).should eq("other = 1")
    target = tree.resolve(expression.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("other")
    typed_parameter_default_text(result, target.span).should eq("other")
    value = tree.resolve(expression.children.last)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    typed_parameter_default_text(result, value.span).should eq("1")
  end

  it "admits shared arithmetic in a typed parameter default" do
    result = typed_parameter_default_result("class Probe\n  def value(item : Int32 = 1 + 2 * 3)\n  end\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    parameter = tree.nodes.find(&.kind.method_parameter?).not_nil!
    default = tree.resolve(parameter.children.last)
    default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    expression = tree.resolve(default.children.first)
    expression.name.should eq("+")
    tree.resolve(expression.children.last).name.should eq("*")
  end

  it "keeps missing and doubled equals rejected with no tree" do
    sources = [
      "class Probe\n  def value(item : Int32 = )\n  end\nend\n",
      "class Probe\n  def value(item : Int32 == 1)\n  end\nend\n",
      "class Probe\n  def value(first : Int32 = 1, second : Int32)\n  end\nend\n",
      "class Probe\n  def value(item : Int32\n    = nil)\n  end\nend\n",
    ]

    sources.each do |source|
      result = typed_parameter_default_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
      result.tree.should be_nil
    end
  end

  it "admits nil through representative method-expression callers and at top level" do
    sources = [
      "class Probe\n  def value\n    nil\n  end\nend\n",
      "class Probe\n  def value\n    item = nil\n  end\nend\n",
      "class Probe\n  def value\n    nil && true\n  end\nend\n",
      "class Probe\n  def value\n    nil.@field\n  end\nend\n",
    ]

    sources.each do |source|
      result = typed_parameter_default_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.tree.not_nil!.nodes.count(&.kind.nil_literal?).should eq(1)
    end

    top_level = typed_parameter_default_result("nil\n")
    top_level.status.should eq(AdamasV2::ParseStatus::Complete), top_level.issue.try(&.message)
    top_level_tree = top_level.tree.not_nil!
    top_level_root = top_level_tree.resolve(top_level_tree.root)
    top_level_root.kind.should eq(AdamasV2::SyntaxNodeKind::NilLiteral)
    top_level_root.span.start_byte.should eq(0)
    top_level_root.span.end_byte.should eq(3)
    String.new(top_level.revision.bytes[top_level_root.span.start_byte.to_i...top_level_root.span.end_byte.to_i]).should eq("nil")
  end

  it "charges defaults to the existing node and AST-depth budgets" do
    source = "class Probe\n  def value(item : Int32 = nil)\n    item\n  end\nend\n"
    defaults = AdamasV2::ParseBudget.new
    defaults.max_nesting.should eq(128)
    defaults.max_nodes.should eq(100_000)
    defaults.max_ast_depth.should eq(256)

    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.parameter_default?).should eq(1)
    tree.nodes.count(&.kind.nil_literal?).should eq(1)

    node_limited = typed_parameter_default_result(source, AdamasV2::ParseBudget.new(max_nodes: tree.nodes.size - 1))
    node_limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    node_limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    node_limited.tree.should be_nil

    maximum_depth = typed_parameter_default_tree_depth(tree)
    maximum_depth.should be > 1
    depth_limited = typed_parameter_default_result(source, AdamasV2::ParseBudget.new(max_ast_depth: maximum_depth - 1))
    depth_limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    depth_limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::AstDepthLimit)
    depth_limited.tree.should be_nil
  end

  it "rejects forged defaults whose wrapper no longer starts at its source equals" do
    source = "class Probe\n  def value(item : Int32 = nil)\n    item\n  end\nend\n"
    result = typed_parameter_default_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.parameter_default?).not_nil!
    invalid_start = AdamasV2::SourceSpan.new(tree.revision, wrapper.span.start_byte + 1, wrapper.span.end_byte)

    expect_raises(ArgumentError) do
      mutate = ->(node : AdamasV2::SyntaxNode) do
        if node.ref == wrapper.ref
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            invalid_start,
            node.name,
            node.value,
            node.children,
            node.call_form,
            node.name_span,
            node.path_is_absolute,
            node.is_struct,
            node.is_abstract,
            node.visibility,
            node.end_span,
            node.integer_literal
          )
        else
          node
        end
      end
      typed_parameter_default_rebuild_tree(tree, mutate)
    end
  end
end
