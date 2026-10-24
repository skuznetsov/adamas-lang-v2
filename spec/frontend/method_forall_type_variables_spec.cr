require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def method_forall_type_variables_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-forall-type-variables", "mem://method-forall-type-variables/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def method_forall_type_variable_names(result : AdamasV2::ParseResult) : Array(String)
  tree = result.tree.not_nil!
  signature = tree.nodes.find(&.kind.method_signature?).not_nil!
  forall = tree.resolve(signature.children.last)
  forall.kind.should eq(AdamasV2::SyntaxNodeKind::ForallTypeParameterList)
  forall.children.map { |ref| tree.resolve(ref).name.not_nil! }
end

private def method_forall_copy_node(node : AdamasV2::SyntaxNode, children : Array(AdamasV2::NodeRef)) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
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
    external_parameter_name: node.external_parameter_name,
    float_literal: node.float_literal
  )
end

describe "method forall type-variable source facts" do
  it "parses a root generic method header admitted by pinned Crystal" do
    source = "def identity(value : T) : T forall T, U # retained header comment\n  value\nend\n"
    result = method_forall_type_variables_parse(source, "root")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    definition = tree.resolve(tree.root)
    definition.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    signature = tree.resolve(definition.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    method_forall_type_variable_names(result).should eq(["T", "U"])
    forall = tree.resolve(signature.children.last)
    forall_start = source.index("forall").not_nil!.to_i64
    forall.span.start_byte.should eq(forall_start)
    forall.span.end_byte.should eq(forall_start + "forall T, U".bytesize.to_i64)
    type_parameters = forall.children.map { |ref| tree.resolve(ref) }
    type_parameters.map(&.name).should eq(["T", "U"])
    type_parameters.map(&.span.start_byte).should eq([
      source.index("forall T").not_nil!.to_i64 + "forall ".bytesize.to_i64,
      source.index(", U").not_nil!.to_i64 + 2_i64,
    ])
    body = tree.resolve(definition.children.last)
    tree.resolve(body.children.first).name.should eq("value")
  end

  it "parses a nominal generic method header admitted by pinned Crystal" do
    source = "class ForallNominalProbe\n  def echo(value : T) : T forall T\n    value\n  end\nend\n"
    result = method_forall_type_variables_parse(source, "nominal")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    method_forall_type_variable_names(result).should eq(["T"])
  end

  it "parses an abstract generic method header admitted by pinned Crystal" do
    source = "abstract class ForallAbstractProbe\n  abstract def echo(value : T) : T forall T\nend\n"
    result = method_forall_type_variables_parse(source, "abstract")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    method_forall_type_variable_names(result).should eq(["T"])
  end

  it "parses a generic method without an explicit result annotation" do
    source = "def identity(value : T) forall T\n  value\nend\n"
    result = method_forall_type_variables_parse(source, "no-result-annotation")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    definition = tree.resolve(tree.root)
    signature = tree.resolve(definition.children.first)
    signature.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::MethodParameter,
      AdamasV2::SyntaxNodeKind::ForallTypeParameterList,
    ])
    method_forall_type_variable_names(result).should eq(["T"])
  end

  it "rejects duplicate, non-constant, and trailing-comma type-variable lists" do
    {
      "duplicate"      => "def echo(value : T) : T forall T, T\n  value\nend\n",
      "non-constant"   => "def echo(value : T) : T forall t\n  value\nend\n",
      "trailing-comma" => "def echo(value : T) : T forall T,\n  value\nend\n",
    }.each do |label, source|
      result = method_forall_type_variables_parse(source, label)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    end
  end

  it "rejects empty or missing variables and newline or comment continuation" do
    {
      "missing-at-eof"        => "def echo(value : T) : T forall",
      "missing-after-keyword" => "def echo(value : T) : T forall\n  value\nend\n",
      "comment-after-keyword" => "def echo(value : T) : T forall # no variable on this line\n  value\nend\n",
      "newline-after-comma"   => "def echo(value : T) : T forall T,\n  U\n  value\nend\n",
      "comment-after-comma"   => "def echo(value : T) : T forall T, # no continuation\n  U\n  value\nend\n",
      "empty-before-comma"    => "def echo(value : T) : T forall , T\n  value\nend\n",
    }.each do |label, source|
      result = method_forall_type_variables_parse(source, label)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete)
    end
  end

  it "rejects a forged forall-list span that omits its source keyword" do
    result = method_forall_type_variables_parse(
      "def identity(value : T) : T forall T\n  value\nend\n",
      "forged-list-span"
    )
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "forall-list-without-keyword") do |node|
        if node.kind.forall_type_parameter_list?
          shortened = AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte + 6, node.span.end_byte)
          AdamasV2::SyntaxNode.new(node.ref, node.kind, shortened, nil, nil, node.children)
        else
          node
        end
      end
    end
  end

  it "rejects foreign ownership and misplaced forall-list children" do
    source = "def identity(value : T) : T forall T\n  value\nend\n"
    result = method_forall_type_variables_parse(source, "forged-list-owner-and-position")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    signature = tree.nodes.find(&.kind.method_signature?).not_nil!
    foreign_arena = AdamasV2::ArenaId.create(tree.revision, "foreign-forall-list")
    foreign_list = AdamasV2::NodeRef.new(foreign_arena, signature.children.last.index)

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "foreign-forall-list-owner") do |node|
        if node.ref == signature.ref
          children = node.children
          children[-1] = foreign_list
          method_forall_copy_node(node, children)
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "misplaced-forall-list") do |node|
        if node.ref == signature.ref
          children = node.children
          forall = children.pop
          children.unshift(forall)
          method_forall_copy_node(node, children)
        else
          node
        end
      end
    end
  end
end
