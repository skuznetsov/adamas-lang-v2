require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def common_definition_header_parse(
  source : String,
  label : String,
  profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::Crystal,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-definition-header", "mem://common-definition-header/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def common_definition_header_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_definition_header_assert_span(
  result : AdamasV2::ParseResult,
  span : AdamasV2::SourceSpan,
  start_byte : Int64,
  expected : String,
) : Nil
  span.validate_for!(result.revision)
  span.start_byte.should eq(start_byte)
  span.end_byte.should eq(start_byte + expected.bytesize.to_i64)
  common_definition_header_text(result, span).should eq(expected)
end

private def common_definition_header_copy_node(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef) = node.children,
  span : AdamasV2::SourceSpan = node.span,
  name_span : AdamasV2::SourceSpan? = node.name_span,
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
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout,
    external_parameter_name: node.external_parameter_name
  )
end

# Build a root-last canonical tree whose source-backed callable is nested under
# an Expressions node instead of being a direct root member. SyntaxTree must
# reject it through the existing root-callable owner authentication.
private def common_definition_header_nest_root_callable(
  tree : AdamasV2::SyntaxTree,
  callable : AdamasV2::SyntaxNode,
  label : String,
) : AdamasV2::SyntaxTree
  root = tree.resolve(tree.root)
  root.kind.expressions?.should be_true
  root.children.size.should eq(3)
  root.children[1].should eq(callable.ref)
  following_ref = root.children[2]
  following = tree.resolve(following_ref)
  following.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  callable.span.end_byte.should be <= following.span.start_byte
  old_root_index = tree.root.index.to_i32
  new_arena = AdamasV2::ArenaId.create(tree.revision, label)
  callable_ref = AdamasV2::NodeRef.new(new_arena, callable.ref.index)
  following_node_ref = AdamasV2::NodeRef.new(new_arena, following_ref.index)
  wrapper_ref = AdamasV2::NodeRef.new(new_arena, old_root_index.to_i64)
  new_root_ref = AdamasV2::NodeRef.new(new_arena, (old_root_index + 1).to_i64)
  wrapper_span = AdamasV2::SourceSpan.new(
    tree.revision, callable.span.start_byte, following.span.end_byte
  )
  nodes = [] of AdamasV2::SyntaxNode

  tree.nodes.each_with_index do |node, index|
    next if index == old_root_index
    children = node.children.map { |child| AdamasV2::NodeRef.new(new_arena, child.index) }
    nodes << AdamasV2::SyntaxNode.new(
      AdamasV2::NodeRef.new(new_arena, index.to_i64),
      node.kind,
      node.span,
      node.name,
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
      external_parameter_name: node.external_parameter_name
    )
  end

  nodes << AdamasV2::SyntaxNode.new(
    wrapper_ref,
    AdamasV2::SyntaxNodeKind::Expressions,
    wrapper_span,
    nil,
    nil,
    [callable_ref, following_node_ref]
  )
  root_children = [
    AdamasV2::NodeRef.new(new_arena, root.children.first.index),
    wrapper_ref,
  ]
  nodes << AdamasV2::SyntaxNode.new(
    new_root_ref,
    root.kind,
    root.span,
    root.name,
    root.value,
    root_children,
    root.call_form,
    root.name_span,
    root.path_is_absolute,
    root.is_struct,
    root.is_abstract,
    root.visibility,
    root.end_span,
    root.integer_literal,
    root.block_parameters,
    root.header_span,
    root.multi_assignment_layout,
    external_parameter_name: root.external_parameter_name
  )
  new_root_ref.index.should eq(nodes.size.to_i64 - 1)
  AdamasV2::SyntaxTree.new(tree.revision, new_arena, new_root_ref, nodes)
end

describe "shared definition headers" do
  it "parses trivia after def and self dots, but rejects trivia before receiver dots" do
    name_gaps = [
      {"lf", "\n"},
      {"crlf", "\r\n"},
      {"comment-lf", " # trivia\n"},
      {"comment-crlf", " # trivia\r\n"},
    ]

    name_gaps.each do |label, gap|
      [
        {"root", "def#{gap}copy\n  1\nend\n"},
        {"nominal", "class Probe\n  def#{gap}copy\n    1\n  end\nend\n"},
      ].each do |scope, source|
        result = common_definition_header_parse(source, "def-name-#{scope}-#{label}")
        result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
        tree = result.tree.not_nil!
        definition = if scope == "root"
                       tree.resolve(tree.root)
                     else
                       tree.nodes.find { |node| node.kind.method_def? && node.name == "copy" }.not_nil!
                     end
        definition.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
        definition.name.should eq("copy")
        common_definition_header_assert_span(
          result, definition.name_span.not_nil!, source.index("copy").not_nil!.to_i64, "copy"
        )
      end
    end

    receiver_name_gaps = [
      {"lf", "\n"},
      {"crlf", "\r\n"},
      {"comment-lf", " # trivia\n"},
    ]
    receiver_name_gaps.each do |label, gap|
      [
        {"root", "def self.#{gap}f(value : Int32)\n  value\nend\n"},
        {"nominal", "class Probe\n  def self.#{gap}f(value : Int32)\n    value\n  end\nend\n"},
      ].each do |scope, source|
        result = common_definition_header_parse(source, "receiver-dot-name-#{scope}-#{label}")
        if scope == "root"
          result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
          result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
          result.tree.should be_nil
          result.root.should be_nil
          common_definition_header_assert_span(
            result,
            result.issue.not_nil!.range.as(AdamasV2::SourceSpan),
            source.index("self").not_nil!.to_i64,
            "self"
          )
        else
          result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
          tree = result.tree.not_nil!
          definition = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
          definition.children.size.should eq(3)
          receiver = tree.resolve(definition.children.first)
          receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
          common_definition_header_assert_span(
            result, receiver.span, source.index("self").not_nil!.to_i64, "self"
          )
          common_definition_header_assert_span(
            result, definition.name_span.not_nil!, source.index("f(").not_nil!.to_i64, "f"
          )
        end
      end
    end

    receiver_dot_gaps = [
      {"lf", "\n"},
      {"crlf", "\r\n"},
      {"comment-lf", " # trivia\n"},
    ]
    receiver_dot_gaps.each do |label, gap|
      [
        {"root", "def self#{gap}.f(value : Int32)\n  value\nend\n"},
        {"nominal", "class Probe\n  def self#{gap}.f(value : Int32)\n    value\n  end\nend\n"},
      ].each do |scope, source|
        result = common_definition_header_parse(source, "receiver-dot-gap-#{scope}-#{label}")
        result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
        issue = result.issue.not_nil!
        issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
        result.tree.should be_nil
        result.root.should be_nil
        common_definition_header_assert_span(
          result,
          issue.range.as(AdamasV2::SourceSpan),
          source.rindex(".f(").not_nil!.to_i64,
          "."
        )
      end
    end
  end

  it "projects a typed root header without a result to a MethodDef" do
    source = "def copy(value : Int32)\n  value\nend\n"
    result = common_definition_header_parse(source, "typed-root-no-result")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.resolve(tree.root)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    method.name.should eq("copy")
    method.children.size.should eq(2)

    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    restriction = tree.resolve(parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    common_definition_header_assert_span(
      result, restriction.span, source.index("Int32").not_nil!.to_i64, "Int32"
    )

    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body_value = tree.resolve(body.children.first)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_value.name.should eq("value")
    common_definition_header_assert_span(
      result, body_value.span, source.rindex("value").not_nil!.to_i64, "value"
    )
  end

  it "projects mixed typed and untyped root formals without rejecting the header" do
    source = "def combine(limit : Int32, flag)\n  flag\nend\n"
    result = common_definition_header_parse(source, "mixed-root-formals")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.resolve(tree.root)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(2)

    parameters = signature.children.map { |ref| tree.resolve(ref) }
    typed = parameters[0]
    untyped = parameters[1]
    typed.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    typed.name.should eq("limit")
    typed.children.size.should eq(1)
    tree.resolve(typed.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    untyped.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    untyped.name.should eq("flag")
    untyped.children.should be_empty
    tree.resolve(tree.resolve(method.children.last).children.first).name.should eq("flag")
  end

  it "parses each root default before binding its own name and binds it for later defaults" do
    source = "def choose(first : Int32 = first, second : Int32 = first)\n  second\nend\n"
    result = common_definition_header_parse(source, "root-default-binding-order")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.resolve(tree.root)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    signature = tree.resolve(method.children.first)
    parameters = signature.children.map { |ref| tree.resolve(ref) }
    parameters.map(&.name).should eq(["first", "second"])

    first_default = tree.resolve(parameters[0].children.last)
    first_default.kind.should eq(AdamasV2::SyntaxNodeKind::ParameterDefault)
    common_definition_header_assert_span(
      result, first_default.span, source.index("= first").not_nil!.to_i64, "= first"
    )
    own_name = tree.resolve(first_default.children.first)
    own_name.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    own_name.call_form.should eq(AdamasV2::CallForm::Implicit)
    own_name.name.should eq("first")

    second_default = tree.resolve(parameters[1].children.last)
    common_definition_header_assert_span(
      result, second_default.span, source.rindex("= first").not_nil!.to_i64, "= first"
    )
    prior_name = tree.resolve(second_default.children.first)
    prior_name.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    prior_name.name.should eq("first")
    body_value = tree.resolve(tree.resolve(method.children.last).children.first)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body_value.name.should eq("second")
  end

  it "accepts a nominal self receiver without a result and preserves header spans" do
    source = "class Box\n  def self.f(value : Int32)\n    value\n  end\nend\n"
    result = common_definition_header_parse(source, "nominal-self-no-result")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    method.children.size.should eq(3)
    common_definition_header_assert_span(
      result,
      method.span,
      source.index("def self.f").not_nil!.to_i64,
      "def self.f(value : Int32)\n    value\n  end"
    )

    receiver = tree.resolve(method.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    common_definition_header_assert_span(
      result, receiver.span, source.index("self.f").not_nil!.to_i64, "self"
    )
    signature = tree.resolve(method.children[1])
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    common_definition_header_assert_span(
      result, signature.span, source.index("(value : Int32)").not_nil!.to_i64, "(value : Int32)"
    )
    parameter = tree.resolve(signature.children.first)
    common_definition_header_assert_span(
      result, parameter.span, source.index("value : Int32").not_nil!.to_i64, "value : Int32"
    )
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    common_definition_header_assert_span(
      result, body.span, source.rindex("value").not_nil!.to_i64, "value"
    )
    nominal_body = tree.resolve(tree.resolve(tree.root).children.last)
    nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    nominal_body.children.should contain(method.ref)
  end

  it "accepts empty parenthesized and zero-width signatures for nominal self receivers" do
    source = "class Box\n  def self.no_args()\n    1\n  end\n  def self.bare\n    2\n  end\nend\n"
    result = common_definition_header_parse(source, "nominal-self-empty-signatures")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    methods = tree.nodes.select { |node| node.kind.method_def? && node.name.try { |name| name.in?("no_args", "bare") } == true }
    methods.size.should eq(2)

    parenthesized = methods.find { |node| node.name == "no_args" }.not_nil!
    parenthesized_signature = tree.resolve(parenthesized.children[1])
    parenthesized_signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    parenthesized_signature.children.should be_empty
    common_definition_header_assert_span(
      result, parenthesized_signature.span, source.index("()").not_nil!.to_i64, "()"
    )

    bare = methods.find { |node| node.name == "bare" }.not_nil!
    bare_signature = tree.resolve(bare.children[1])
    bare_signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    bare_signature.children.should be_empty
    bare_signature.span.start_byte.should eq(bare_signature.span.end_byte)
    bare_signature.span.validate_for!(result.revision)
  end

  it "keeps root self receivers unsupported while preserving visibility projection context" do
    root_source = "private def copy(value : Int32)\n  value\nend\n"
    root_result = common_definition_header_parse(root_source, "root-visibility-method-shape")
    root_result.status.should eq(AdamasV2::ParseStatus::Complete), root_result.issue.try(&.message)
    root_tree = root_result.tree.not_nil!
    wrapper = root_tree.resolve(root_tree.root)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    root_method = root_tree.resolve(wrapper.children.first)
    root_method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    root_method.name.should eq("copy")

    unsupported_root_source = "private def self.copy(value : Int32)\n  value\nend\n"
    unsupported_root = common_definition_header_parse(unsupported_root_source, "root-visibility-self-receiver")
    unsupported_root.status.should eq(AdamasV2::ParseStatus::Unsupported), unsupported_root.issue.try(&.message)
    unsupported_root.tree.should be_nil
    unsupported_root.root.should be_nil

    nominal_source = "class Box\n  private def self.copy(value : Int32)\n    value\n  end\nend\n"
    nominal_result = common_definition_header_parse(nominal_source, "nominal-visibility-self-receiver")
    nominal_result.status.should eq(AdamasV2::ParseStatus::Complete), nominal_result.issue.try(&.message)
    nominal_tree = nominal_result.tree.not_nil!
    nominal_method = nominal_tree.nodes.find { |node| node.kind.method_def? && node.name == "copy" }.not_nil!
    nominal_method.children.size.should eq(3)
    nominal_wrapper = nominal_tree.nodes.find do |node|
      node.kind.visibility_modifier? && node.children.first? == nominal_method.ref
    end.not_nil!
    nominal_wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
  end

  it "admits Self parameter types through the existing direct and visibility header routes" do
    direct_source = "class Box\n  def copy(value : self)\n    value\n  end\nend\n"
    direct = common_definition_header_parse(direct_source, "direct-nominal-self-parameter")
    direct.status.should eq(AdamasV2::ParseStatus::Complete), direct.issue.try(&.message)
    direct_tree = direct.tree.not_nil!
    method = direct_tree.nodes.find { |node| node.kind.method_def? && node.name == "copy" }.not_nil!
    signature = direct_tree.resolve(method.children.first)
    parameter = direct_tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    direct_tree.resolve(parameter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    direct_tree.resolve(direct_tree.resolve(direct_tree.root).children.last).kind.should eq(
      AdamasV2::SyntaxNodeKind::NominalBody
    )

    admitted_sources = [
      {"root", "private def copy(value : self)\n  value\nend\n"},
      {"nominal-visibility", "class Box\n  private def copy(value : self)\n    value\n  end\nend\n"},
    ]
    admitted_sources.each do |label, source|
      result = common_definition_header_parse(source, "self-parameter-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "copy" }.not_nil!
      signature = tree.resolve(method.children.first)
      parameter = tree.resolve(signature.children.first)
      restriction = tree.resolve(parameter.children.first)
      restriction.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
      common_definition_header_assert_span(
        result, restriction.span, source.index("self").not_nil!.to_i64, "self"
      )

      if label == "root"
        tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
      else
        tree.nodes.any? do |node|
          node.kind.visibility_modifier? && node.children.first? == method.ref
        end.should be_true
      end
    end
  end

  it "refuses root visibility signatures whose nodes require a nominal owner" do
    cases = [
      {"external-alias", "private def copy(source value : Int32)\n  value\nend\n"},
      {"instance-variable", "private def initialize(@value : Int32)\nend\n"},
      {"keyword-separator", "private def copy(*, value : Int32)\n  value\nend\n"},
      {"block-parameter", "private def copy(&callback : -> NodeRef)\n  callback\nend\n"},
    ]

    cases.each do |label, source|
      result = common_definition_header_parse(source, "root-visibility-unprojectable-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      result.issue.not_nil!.message.should contain("root visibility method header form")
      result.tree.should be_nil
      result.root.should be_nil
    end
  end

  it "admits a source-authenticated Self result in a root visibility method" do
    source = "private def copy : self\n  nil\nend\n"
    result = common_definition_header_parse(source, "root-visibility-self-result")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    wrapper = tree.resolve(tree.root)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    method = tree.resolve(wrapper.children.first)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::SelfType)
    common_definition_header_assert_span(
      result, result_type.span, source.index("self").not_nil!.to_i64, "self"
    )
  end

  it "keeps the fully typed root FunctionDef and scalar lowering shape" do
    source = "answer()\ndef answer() : Int32\n  42\nend\n"
    result = common_definition_header_parse(source, "typed-root-scalar-compatibility")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    root.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SyntaxNodeKind::FunctionDef,
    ])
    definition = tree.resolve(root.children.last)
    definition.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
    definition.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::FunctionSignature,
      AdamasV2::SyntaxNodeKind::FunctionBody,
    ])
    signature = tree.resolve(definition.children.first)
    signature.children.size.should eq(1)
    result_type = tree.resolve(signature.children.first)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    common_definition_header_assert_span(
      result, signature.span, source.index("() : Int32").not_nil!.to_i64, "() : Int32"
    )
    body = tree.resolve(definition.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionBody)
    body_value = tree.resolve(body.children.first)
    body_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    body_value.value.should eq("42")

    lowering = AdamasV2::ScalarProgramLowerer.new(
      result.revision, tree, parse_result: result
    ).lower
    lowering.success?.should be_true, lowering.diagnostic.try(&.message)
    program = lowering.program.not_nil!
    program.functions.size.should eq(1)
    function = program.functions.first
    function.name.should eq("answer")
    function.result_type.should eq(AdamasV2::ScalarValueType::Int32)
    function.definition_ref.should eq(definition.ref)
    scalar_body = function.body.resolve(function.body.root)
    scalar_body.kind.should eq(AdamasV2::ScalarNodeKind::Sequence)
    scalar_value = function.body.resolve(scalar_body.children.first)
    scalar_value.kind.should eq(AdamasV2::ScalarNodeKind::Int32Literal)
    scalar_value.value.should eq(42)
    program.main.resolve(program.main.root).kind.should eq(AdamasV2::ScalarNodeKind::Sequence)
    program.main.resolve(program.main.resolve(program.main.root).children.first).kind.should eq(
      AdamasV2::ScalarNodeKind::FunctionCall
    )
  end

  it "parses the same while-return body under typed and untyped root headers" do
    cases = [
      {
        "typed-result",
        "def transfer() : Int32\n  while true\n    return 1\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::FunctionDef,
        AdamasV2::SyntaxNodeKind::FunctionBody,
      },
      {
        "untyped",
        "def transfer\n  while true\n    return 1\n  end\nend\n",
        AdamasV2::SyntaxNodeKind::MethodDef,
        AdamasV2::SyntaxNodeKind::MethodBody,
      },
    ]

    cases.each do |label, source, definition_kind, body_kind|
      result = common_definition_header_parse(source, "root-body-profile-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      definition = tree.resolve(tree.root)
      definition.kind.should eq(definition_kind)
      body = tree.resolve(definition.children.last)
      body.kind.should eq(body_kind)
      body.children.size.should eq(1)

      loop_node = tree.resolve(body.children.first)
      loop_node.kind.should eq(AdamasV2::SyntaxNodeKind::While)
      loop_node.children.size.should eq(2)
      tree.resolve(loop_node.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
      returned = tree.resolve(loop_node.children.last)
      returned.kind.should eq(AdamasV2::SyntaxNodeKind::Return)
      returned.children.size.should eq(1)
      value = tree.resolve(returned.children.first)
      value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      value.value.should eq("1")
      common_definition_header_assert_span(
        result, returned.span, source.index("return 1").not_nil!.to_i64, "return 1"
      )
    end
  end

  it "admits direct typed locals in root callable bodies" do
    sources = [
      {"legacy-function", "def typed() : Int32\n  local : Int32 = 1\n  local\nend\n"},
      {"projected-method", "def typed(value : Int32)\n  local : Int32 = 1\n  local\nend\n"},
      {"visibility-method", "private def typed() : Int32\n  local : Int32 = 1\n  local\nend\n"},
    ]

    sources.each do |label, source|
      result = common_definition_header_parse(source, "root-typed-local-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      callable = tree.resolve(tree.root)
      callable = tree.resolve(callable.children.first) if callable.kind.visibility_modifier?
      expected_kind = label == "legacy-function" ? AdamasV2::SyntaxNodeKind::FunctionDef : AdamasV2::SyntaxNodeKind::MethodDef
      callable.kind.should eq(expected_kind)

      body = tree.resolve(callable.children.last)
      expected_body_kind = label == "legacy-function" ? AdamasV2::SyntaxNodeKind::FunctionBody : AdamasV2::SyntaxNodeKind::MethodBody
      body.kind.should eq(expected_body_kind)
      declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
      declaration.children.size.should eq(3)
      target, type, initializer = declaration.children.map { |reference| tree.resolve(reference) }
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      target.name.should eq("local")
      type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      initializer.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      initializer.value.should eq("1")
      later_read = tree.nodes.find do |node|
        node.kind.var? && node.name == "local" && node.span.start_byte >= declaration.span.end_byte
      end.not_nil!
      later_read.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      later_read.name.should eq("local")
      common_definition_header_assert_span(
        result, declaration.span, source.index("local : Int32 = 1").not_nil!.to_i64, "local : Int32 = 1"
      )
    end
  end

  it "admits While Return under a source-owned root visibility MethodDef" do
    source = "private def transfer() : Int32\n  while true\n    return 1\n  end\nend\n"
    result = common_definition_header_parse(source, "root-visibility-while-return")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    wrapper = tree.resolve(tree.root)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::VisibilityModifier)
    definition = tree.resolve(wrapper.children.first)
    definition.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    body = tree.resolve(definition.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    loop_node = tree.resolve(body.children.first)
    loop_node.kind.should eq(AdamasV2::SyntaxNodeKind::While)
    returned = tree.resolve(loop_node.children.last)
    returned.kind.should eq(AdamasV2::SyntaxNodeKind::Return)
    common_definition_header_assert_span(
      result, returned.span, source.index("return 1").not_nil!.to_i64, "return 1"
    )
    tree.nodes.count(&.kind.return?).should eq(1)
    tree.root.index.should eq(tree.nodes.size.to_i64 - 1)
  end

  it "refuses a projected root MethodDef in scalar lowering with its source span" do
    source = "def typed(value : Int32)\n  value\nend\n"
    result = common_definition_header_parse(source, "root-method-native-refusal")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.resolve(tree.root)
    method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)

    lowering = AdamasV2::ScalarProgramLowerer.new(
      result.revision, tree, parse_result: result
    ).lower
    lowering.success?.should be_false
    lowering.program.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    span = diagnostic.range.as(AdamasV2::SourceSpan)
    common_definition_header_assert_span(
      result, span, method.span.start_byte, common_definition_header_text(result, method.span)
    )
  end

  it "refuses typed-root Return in scalar lowering after parsing the shared body" do
    source = "transfer()\ndef transfer() : Int32\n  while true\n    return 1\n  end\nend\n"
    result = common_definition_header_parse(source, "typed-root-return-native-refusal")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    definition = tree.nodes.find(&.kind.function_def?).not_nil!
    body = tree.resolve(definition.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionBody)

    lowering = AdamasV2::ScalarProgramLowerer.new(
      result.revision, tree, parse_result: result
    ).lower
    lowering.success?.should be_false
    lowering.program.should be_nil
    diagnostic = lowering.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    span = diagnostic.range.as(AdamasV2::SourceSpan)
    common_definition_header_assert_span(
      result, span, source.index("return 1").not_nil!.to_i64, "return 1"
    )
  end

  it "rejects forged root definition owner, revision, and end-boundary routes" do
    source = "0\ndef transfer() : Int32\n  while true\n    return 1\n  end\nend\n2\n"
    result = common_definition_header_parse(source, "root-return-owner-forgery")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    definition = tree.nodes.find(&.kind.function_def?).not_nil!

    expect_raises(ArgumentError) do
      common_definition_header_nest_root_callable(
        tree, definition, "nested-root-function-owner"
      )
    end

    foreign_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("common-definition-header-foreign-root", "mem://common-definition-header/foreign-root", "root"),
      source.to_slice
    )
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "foreign-root-definition-span") do |node|
        if node.kind.function_def?
          foreign_span = AdamasV2::SourceSpan.new(
            foreign_revision, node.span.start_byte, node.span.end_byte
          )
          common_definition_header_copy_node(node, span: foreign_span)
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "extended-root-definition-span") do |node|
        if node.kind.function_def?
          forged_end = source.rindex("2").not_nil!.to_i64 + 1
          forged_span = AdamasV2::SourceSpan.new(
            tree.revision, node.span.start_byte, forged_end
          )
          common_definition_header_copy_node(node, span: forged_span)
        else
          node
        end
      end
    end
  end

  it "authenticates scalar root FunctionDef ownership without Return or While" do
    source = "0\ndef scalar() : Int32\n  1\nend\n2\n"
    result = common_definition_header_parse(source, "scalar-root-function-owner-forgery")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    definition = tree.nodes.find(&.kind.function_def?).not_nil!
    signature = tree.resolve(definition.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
    body = tree.resolve(definition.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionBody)
    body.children.size.should eq(1)
    tree.resolve(body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    error = expect_raises(ArgumentError) do
      common_definition_header_nest_root_callable(
        tree, definition, "nested-scalar-root-function-owner"
      )
    end
    error.message.should eq("FunctionDef must be a source-authenticated root callable")
  end

  it "rejects forged root MethodDef owner, revision, and end-boundary routes" do
    source = "0\ndef transfer\n  while true\n    return 1\n  end\nend\n2\n"
    result = common_definition_header_parse(source, "root-method-return-owner-forgery")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    method = tree.nodes.find(&.kind.method_def?).not_nil!

    expect_raises(ArgumentError) do
      common_definition_header_nest_root_callable(
        tree, method, "nested-root-method-owner"
      )
    end

    foreign_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("common-definition-header-foreign-method", "mem://common-definition-header/foreign-method", "root"),
      source.to_slice
    )
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "foreign-root-method-span") do |node|
        if node.kind.method_def?
          foreign_span = AdamasV2::SourceSpan.new(
            foreign_revision, node.span.start_byte, node.span.end_byte
          )
          common_definition_header_copy_node(node, span: foreign_span)
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "extended-root-method-span") do |node|
        if node.kind.method_def?
          forged_end = source.rindex("2").not_nil!.to_i64 + 1
          forged_span = AdamasV2::SourceSpan.new(
            tree.revision, node.span.start_byte, forged_end
          )
          common_definition_header_copy_node(node, span: forged_span)
        else
          node
        end
      end
    end
  end

  it "rejects a forged root MethodDef name span inside a comment" do
    source = "def #transfer\ntransfer\n  while true\n    return 1\n  end\nend\n"
    result = common_definition_header_parse(source, "root-method-name-in-comment")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "transfer" }.not_nil!

    comment_name_start = source.index("#transfer").not_nil!.to_i64 + 1
    forged_name_span = AdamasV2::SourceSpan.new(
      tree.revision,
      comment_name_start,
      comment_name_start + "transfer".bytesize.to_i64
    )
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "root-method-name-in-comment") do |node|
        if node.ref == method.ref
          common_definition_header_copy_node(node, name_span: forged_name_span)
        else
          node
        end
      end
    end
  end

  it "rejects a malformed formal list without publishing a partial tree" do
    result = common_definition_header_parse(
      "def invalid(first : Int32,, second : Int32)\n  first\nend\n",
      "malformed-formal-list"
    )
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "rejects non-Crystal trivia around type colons before AST projection" do
    trivia = [
      {"lf", "\n", 1},
      {"crlf", "\r\n", 2},
      {"comment-lf", " # trivia\n", 1},
      {"comment-crlf", " # trivia\r\n", 1},
    ]

    trivia.each do |label, gap, newline_width|
      root_parameter_source = "def copy(value#{gap}: Int32) : Int32\n  value\nend\n"
      root_parameter_result = common_definition_header_parse(root_parameter_source, "root-parameter-colon-#{label}")
      root_parameter_result.status.should eq(AdamasV2::ParseStatus::Rejected), root_parameter_result.issue.try(&.message)
      root_parameter_issue = root_parameter_result.issue.not_nil!
      root_parameter_issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      root_parameter_result.tree.should be_nil
      root_parameter_result.root.should be_nil
      root_parameter_colon = root_parameter_source.index("value#{gap}").not_nil!.to_i64 + "value#{gap}".bytesize.to_i64
      common_definition_header_assert_span(
        root_parameter_result,
        root_parameter_issue.range.as(AdamasV2::SourceSpan),
        root_parameter_colon,
        ":"
      )

      parameter_source = "class Probe\n  def f(first#{gap}: Int32 = 1, second : Int32 = first) : Int32\n    second\n  end\nend\n"
      parameter_result = common_definition_header_parse(parameter_source, "parameter-colon-#{label}")
      parameter_result.status.should eq(AdamasV2::ParseStatus::Rejected), parameter_result.issue.try(&.message)
      parameter_issue = parameter_result.issue.not_nil!
      parameter_issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      parameter_result.tree.should be_nil
      parameter_result.root.should be_nil
      parameter_colon = parameter_source.index("first#{gap}").not_nil!.to_i64 + "first#{gap}".bytesize.to_i64
      common_definition_header_assert_span(
        parameter_result,
        parameter_issue.range.as(AdamasV2::SourceSpan),
        parameter_colon,
        ":"
      )

      result_source = "class Probe\n  def f(first : Int32 = 1, second : Int32 = first) :#{gap}Int32\n    second\n  end\nend\n"
      result_result = common_definition_header_parse(result_source, "result-colon-#{label}")
      result_result.status.should eq(AdamasV2::ParseStatus::Rejected), result_result.issue.try(&.message)
      result_issue = result_result.issue.not_nil!
      result_issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      result_result.tree.should be_nil
      result_result.root.should be_nil
      result_colon = result_source.index(") :").not_nil!.to_i64 + 2
      newline_start = result_colon + 1 + gap.bytesize.to_i64 - newline_width.to_i64
      newline_text = newline_width == 2 ? "\r\n" : "\n"
      common_definition_header_assert_span(
        result_result,
        result_issue.range.as(AdamasV2::SourceSpan),
        newline_start,
        newline_text
      )
    end

    [{"space", " "}, {"tab", "\t"}].each do |label, gap|
      source = "def f(first : Int32 = 1, second : Int32 = first) : Int32#{gap}second\nend\n"
      result = common_definition_header_parse(source, "root-body-separator-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      result.tree.should be_nil
      result.root.should be_nil
      common_definition_header_assert_span(
        result,
        issue.range.as(AdamasV2::SourceSpan),
        source.rindex("second").not_nil!.to_i64,
        "second"
      )
    end

    untyped_source = "def f(\nfirst, second)\n  1\nend\n"
    untyped_result = common_definition_header_parse(untyped_source, "root-untyped-after-open-lf")
    untyped_result.status.should eq(AdamasV2::ParseStatus::Unsupported), untyped_result.issue.try(&.message)
    untyped_issue = untyped_result.issue.not_nil!
    untyped_issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    untyped_result.tree.should be_nil
    untyped_result.root.should be_nil
    untyped_open = untyped_source.index("(\n").not_nil!.to_i64
    common_definition_header_assert_span(
      untyped_result,
      untyped_issue.range.as(AdamasV2::SourceSpan),
      untyped_open,
      "(\nfirst, second)"
    )

    [{"lf", "\n"}, {"crlf", "\r\n"}].each do |label, gap|
      source = "def copy(value : Int32) :#{gap}Int32\n  value\nend\n"
      result = common_definition_header_parse(source, "legacy-typed-result-gap-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      result.tree.should be_nil
      result.root.should be_nil
      result_colon = source.index(") :").not_nil!.to_i64 + 2
      newline_start = result_colon + 1
      common_definition_header_assert_span(
        result,
        issue.range.as(AdamasV2::SourceSpan),
        newline_start,
        gap
      )
    end
  end

  it "rejects Crystal definition result colons attached to a symbol name" do
    [
      {"root-ordinary", "def value :Int32\n  1\nend\n", "def value :Int32"},
      {"root-typed", "def value(input : Int32) :Int32\n  input\nend\n", ") :Int32"},
      {"root-setter", "def value= :Int32\n  1\nend\n", "def value= :Int32"},
      {"quoted-symbol", "def value :\"Any\"\n  1\nend\n", "def value :\"Any\""},
      {"instance-ordinary", "class Probe\n  def value :Int32\n    1\n  end\nend\n", "def value :Int32"},
      {"unicode-type", "class Probe\n  def color :Цвет\n    1\n  end\nend\n", "def color :Цвет"},
      {"setter-no-parens", "class Probe\n  def value= :Int32\n    1\n  end\nend\n", "def value= :Int32"},
      {"setter-typed", "class Probe\n  def value=(input : Int32) :Int32\n    input\n  end\nend\n", ") :Int32"},
    ].each do |label, source, marker|
      result = common_definition_header_parse(source, "compact-result-colon-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
      issue.message.should eq("a space is mandatory between ':' and return type")
      colon = source.index(marker).not_nil!.to_i64 + marker.rindex(':').not_nil!.to_i64
      common_definition_header_assert_span(result, issue.range.as(AdamasV2::SourceSpan), colon, ":")
    end

    arrow_source = "def value :-> Int32\n  1\nend\n"
    arrow_result = common_definition_header_parse(arrow_source, "compact-proc-arrow-result-colon")
    arrow_result.status.should eq(AdamasV2::ParseStatus::Rejected), arrow_result.issue.try(&.message)
    arrow_issue = arrow_result.issue.not_nil!
    arrow_issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    arrow_issue.message.should eq("a space is mandatory between ':' and return type")
    arrow_colon = arrow_source.index(":->").not_nil!.to_i64
    common_definition_header_assert_span(
      arrow_result,
      arrow_issue.range.as(AdamasV2::SourceSpan),
      arrow_colon,
      ":"
    )

    [
      {"root-tab", "def value :\tInt32\n  1\nend\n"},
      {"setter-tab", "class Probe\n  def value= :\tInt32\n    1\n  end\nend\n"},
      {"compact-group", "def value :(Int32)\n  1\nend\n"},
      {"compact-tuple", "def value :{Int32, Int32}\n  {1, 2}\nend\n"},
      {"unicode-type-space", "class Probe\n  def color : Цвет\n    1\n  end\nend\n"},
    ].each do |label, source|
      result = common_definition_header_parse(source, "horizontal-result-colon-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    end

    adamas_source = "def value :Int32\n  1\nend\n"
    adamas_result = common_definition_header_parse(
      adamas_source,
      "adamas-compact-result-colon",
      AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    )
    adamas_result.status.should eq(AdamasV2::ParseStatus::Complete), adamas_result.issue.try(&.message)
  end

  it "reports a parsed Crystal Proc input at its arrow instead of as a malformed parameter list" do
    source = "class Probe\n  def h(f : Int32 -> Int32) : Int32\n    1\n  end\nend\n"
    result = common_definition_header_parse(source, "unsupported-crystal-proc-input")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("Proc types are outside the parser slice in this type position")
    common_definition_header_assert_span(
      result,
      issue.range.as(AdamasV2::SourceSpan),
      source.index("->").not_nil!.to_i64,
      "->"
    )

    adamas_source = "class Probe\n  def h(&block : UInt64 -> UInt64) : UInt64\n    1_u64\n  end\nend\n"
    adamas_result = common_definition_header_parse(
      adamas_source,
      "adamas-typed-block-proc-control",
      AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    )
    adamas_result.status.should eq(AdamasV2::ParseStatus::Complete), adamas_result.issue.try(&.message)
  end

  it "refuses supported ordinary Proc parameter shapes at their authored arrow in both profiles" do
    [
      {"crystal-grouped", "(Int32 -> Int32)", AdamasV2::SourceLanguageProfile::Crystal},
      {"adamas-grouped", "(Int32 -> Int32)", AdamasV2::SourceLanguageProfile::ExperimentalAdamas},
      {"crystal-nullable", "(Int32 -> Int32)?", AdamasV2::SourceLanguageProfile::Crystal},
      {"adamas-nullable", "(Int32 -> Int32)?", AdamasV2::SourceLanguageProfile::ExperimentalAdamas},
      {"crystal-pointer", "(Int32 -> Int32)*", AdamasV2::SourceLanguageProfile::Crystal},
      {"adamas-pointer", "(Int32 -> Int32)*", AdamasV2::SourceLanguageProfile::ExperimentalAdamas},
      {"crystal-union", "(Int32 -> Int32) | Nil", AdamasV2::SourceLanguageProfile::Crystal},
      {"adamas-union", "(Int32 -> Int32) | Nil", AdamasV2::SourceLanguageProfile::ExperimentalAdamas},
      {"crystal-omitted-input", "-> Int32", AdamasV2::SourceLanguageProfile::Crystal},
      {"adamas-omitted-input", "-> Int32", AdamasV2::SourceLanguageProfile::ExperimentalAdamas},
    ].each do |label, restriction, profile|
      source = "class Probe\n  def h(f : #{restriction})\n    1\n  end\nend\n"
      result = common_definition_header_parse(source, "unsupported-proc-parameter-#{label}", profile)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should eq("Proc types are outside the parser slice in this type position")
      common_definition_header_assert_span(
        result,
        issue.range.as(AdamasV2::SourceSpan),
        source.index("->").not_nil!.to_i64,
        "->"
      )
    end
  end

  it "points root Adamas grouped and omitted-input Proc parameter refusals at the arrow" do
    [
      {"grouped", "(Int32 -> Int32)"},
      {"omitted-input", "-> Int32"},
    ].each do |label, restriction|
      source = "def h(f : #{restriction})\n  1\nend\n"
      result = common_definition_header_parse(
        source,
        "root-adamas-proc-parameter-#{label}",
        AdamasV2::SourceLanguageProfile::ExperimentalAdamas
      )
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should eq("Proc types are outside the parser slice in this type position")
      common_definition_header_assert_span(
        result,
        issue.range.as(AdamasV2::SourceSpan),
        source.index("->").not_nil!.to_i64,
        "->"
      )
    end
  end

  it "keeps Proc literals inside typeof under their expression owner" do
    source = "class Probe\n  def h(value : typeof(-> { 1 }))\n    1\n  end\nend\n"
    result = common_definition_header_parse(source, "typeof-proc-literal-method-parameter")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.issue.not_nil!.message.should eq("ProcLiteral is outside an admitted expression owner")
  end

  it "points nominal Adamas generic binders at type and reports their scope" do
    source = "class Probe\n  def h(value : type T) -> T\n    value\n  end\nend\n"
    result = common_definition_header_parse(
      source,
      "nominal-adamas-generic-binder-root-only",
      AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    )
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("explicit type binders require an ungrouped root Adamas def input")
    common_definition_header_assert_span(
      result,
      issue.range.as(AdamasV2::SourceSpan),
      source.index("type T").not_nil!.to_i64,
      "type"
    )
  end

  it "points Adamas type notation outside root generic inputs at the authored marker" do
    [
      {"class Probe\n  def h(items : Array of UInt64); 1; end\nend\n", "of", "'of' type applications are only supported in input restrictions of a root Adamas def"},
      {"class Probe\n  def h(&block : type T); 1; end\nend\n", "type", "explicit type binders require an ungrouped root Adamas def input"},
      {"lib L\n  fun h(value : type T)\nend\n", "type", "explicit type binder notation is outside the C binding ABI slice. Use concrete ABI types"},
      {"def h(f : (type T -> T)) -> T\n  f\nend\n", "type", "explicit type binders require an ungrouped root Adamas def input"},
    ].each_with_index do |(source, marker, message), index|
      result = common_definition_header_parse(
        source,
        "unsupported-adamas-type-position-#{index}",
        AdamasV2::SourceLanguageProfile::ExperimentalAdamas
      )
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should eq(message)
      common_definition_header_assert_span(
        result,
        issue.range.as(AdamasV2::SourceSpan),
        source.index(marker).not_nil!.to_i64,
        marker
      )
    end
  end

  it "points unsupported nested and expression-owned Proc types at their authored arrow" do
    [
      "def h(f : Int32 | -> Int32); 1; end\n",
      "def h(f : Array(Int32 -> Int32)); 1; end\n",
      "def h(x); x.is_a?(Int32 -> Int32); end\n",
      "def h(x); x.as(Int32 -> Int32); end\n",
      "def h(x, bytes : UInt8[typeof(x.as(Int32 -> Int32))]); 1; end\n",
    ].each_with_index do |source, index|
      AdamasV2::SourceLanguageProfile.each do |profile|
        result = common_definition_header_parse(source, "unsupported-nested-proc-#{index}-#{profile}", profile)
        result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
        result.tree.should be_nil
        issue = result.issue.not_nil!
        issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
        issue.message.should eq("Proc types are outside the parser slice in this type position")
        common_definition_header_assert_span(
          result,
          issue.range.as(AdamasV2::SourceSpan),
          source.index("->").not_nil!.to_i64,
          "->"
        )
      end
    end
  end

  it "keeps double-splat formals tree-free and Unsupported" do
    source = "def g(**o)\n  o\nend\n"
    result = common_definition_header_parse(source, "unsupported-double-splat-formal")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    unsupported_start = source.index("**").not_nil!.to_i64
    unsupported_span = issue.range.as(AdamasV2::SourceSpan)
    common_definition_header_assert_span(
      result,
      unsupported_span,
      unsupported_start,
      "**"
    )
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "keeps exponentiation in a method body distinct from double-splat formals" do
    source = "def g(value)\n  value ** other\nend\n"
    result = common_definition_header_parse(source, "method-body-exponentiation")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("exponentiation is outside the expression slice")
    common_definition_header_assert_span(
      result,
      issue.range.as(AdamasV2::SourceSpan),
      source.index("**").not_nil!.to_i64,
      "**"
    )
  end

  it "does not classify separated stars as a double-splat formal" do
    source = "def g(* *o)\n  o\nend\n"
    result = common_definition_header_parse(source, "spaced-stars-are-not-double-splat")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("bare method keyword-only separator must be followed by ','")
  end

  [
    {"**options", "**", "double-splat definition parameters"},
    {"left : UInt64, **options", "**", "double-splat definition parameters"},
    {"external value : UInt64", "external", "external parameter names"},
    {"@value : UInt64", "@value", "instance variable parameters"},
    {"left : UInt64, *, right : UInt64", "*", "keyword-only separators"},
    {"left, *, right : UInt64", "*", "keyword-only separator requires typed parameters"},
  ].each do |formals, marker, message|
    it "locates an unsupported root formal in #{formals}" do
      source = "# café\ndef pick(#{formals}) : UInt64\n  1_u64\nend\n"
      result = common_definition_header_parse(source, "unsupported-root-formal", AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should contain(message)
      common_definition_header_assert_span(result, issue.range.as(AdamasV2::SourceSpan), source.byte_index(marker).not_nil!.to_i64, marker)
      result.tree.should be_nil
      result.root.should be_nil
    end
  end

  it "reports a root Adamas block formal before treating its Proc type as a generic binder" do
    source = "def h(&b : -> UInt64)\n  1_u64\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "common-definition-header",
        "mem://common-definition-header/unsupported-root-block-formal.adm",
        "root"
      ),
      source.to_slice
    )
    result = AdamasV2::Parser.new(
      revision,
      language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    ).parse

    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("block parameters are outside the root def slice")
    common_definition_header_assert_span(
      result,
      issue.range.as(AdamasV2::SourceSpan),
      source.index("&b").not_nil!.to_i64,
      "&b : -> UInt64"
    )
  end

  it "rejects receiver methods detached from their nominal owner or foreign revision" do
    source = "class Box\n  def self.f(value : Int32)\n    value\n  end\nend\n"
    result = common_definition_header_parse(source, "receiver-owner-forgery")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, method.ref, "orphan-receiver-method") { |node| node }
    end

    foreign_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("common-definition-header-foreign", "mem://common-definition-header/foreign", "root"),
      source.to_slice
    )
    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "foreign-receiver-span") do |node|
        if node.kind.method_self_receiver?
          foreign_span = AdamasV2::SourceSpan.new(
            foreign_revision, node.span.start_byte, node.span.end_byte
          )
          AdamasV2::SyntaxNode.new(
            node.ref, node.kind, foreign_span, node.name, node.value, node.children,
            node.call_form, node.name_span, node.path_is_absolute, node.is_struct,
            node.is_abstract, node.visibility, node.end_span, node.integer_literal,
            node.block_parameters, node.header_span, node.multi_assignment_layout,
            external_parameter_name: node.external_parameter_name
          )
        else
          node
        end
      end
    end
  end
end
