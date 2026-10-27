require "../spec_helper"

private def generic_type_guard_parse(
  source : String,
  budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-type-guard", "mem://generic-type-guard/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, budget).parse
end

private def generic_type_guard_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def generic_type_guard_replace(
  tree : AdamasV2::SyntaxTree,
  replacement : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map { |node| node.ref == replacement.ref ? replacement : node }
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

private def generic_type_guard_clone(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef),
  span : AdamasV2::SourceSpan,
  name : String?,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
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
    node.integer_literal
  )
end

private def generic_type_guard_forged_spaced_generic : AdamasV2::SyntaxTree
  source = "Array (Int32)"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-type-guard-forged-gap", "mem://generic-type-guard/forged-gap", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "forged-generic-gap")
  nodes = [] of AdamasV2::SyntaxNode
  append = ->(kind : AdamasV2::SyntaxNodeKind, span : AdamasV2::SourceSpan, children : Array(AdamasV2::NodeRef), name : String?) do
    ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
    nodes << AdamasV2::SyntaxNode.new(ref, kind, span, name, nil, children)
    ref
  end
  span = ->(first : Int64, last : Int64) { AdamasV2::SourceSpan.new(revision, first, last) }

  base_segment = append.call(AdamasV2::SyntaxNodeKind::PathSegment, span.call(0_i64, 5_i64), [] of AdamasV2::NodeRef, "Array")
  base_path = append.call(AdamasV2::SyntaxNodeKind::Path, span.call(0_i64, 5_i64), [base_segment], nil)
  argument_segment = append.call(AdamasV2::SyntaxNodeKind::PathSegment, span.call(7_i64, 12_i64), [] of AdamasV2::NodeRef, "Int32")
  argument_path = append.call(AdamasV2::SyntaxNodeKind::Path, span.call(7_i64, 12_i64), [argument_segment], nil)
  generic = append.call(
    AdamasV2::SyntaxNodeKind.parse("GenericType"),
    span.call(0_i64, 13_i64),
    [base_path, argument_path],
    nil
  )
  AdamasV2::SyntaxTree.new(revision, arena, generic, nodes)
end

describe "generic type syntax guards" do
  it "admits positional numeric type arguments but rejects named and mixed numeric forms" do
    positional_source = "class Box\n  def take(value : StaticArray(UInt8, 128))\n    128\n  end\nend\n"
    positional = generic_type_guard_parse(positional_source)
    positional.status.should eq(AdamasV2::ParseStatus::Complete), positional.issue.try(&.message)
    positional_tree = positional.tree.not_nil!
    positional_tree.nodes.count(&.kind.number_literal?).should eq(2)

    rejected_sources = [
      {"standalone numeric type", "class Box\n  def take(value : 128)\n    value\n  end\nend\n"},
      {"named numeric argument", "class Box\n  def take(value : Box(size: 128))\n    value\n  end\nend\n"},
      {"mixed named and positional arguments", "class Box\n  def take(value : Box(size: Int32, 128))\n    value\n  end\nend\n"},
    ]
    rejected_sources.each do |label, source|
      result = generic_type_guard_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
    end
  end

  it "preserves recursive Path, GenericType, and NilableType ownership and source spans" do
    source = "class Box\n  def take(value : Hash(String, Array(Int32?))?) : Array(String)\n    value\n  end\nend\n"
    result = generic_type_guard_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    generic_nodes = tree.nodes.select { |node| node.kind.to_s == "GenericType" }
    generic_nodes.size.should eq(3)

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "take" }.not_nil!
    signature = tree.resolve(method.children.first)
    parameter = tree.resolve(signature.children.first)
    outer_nilable = tree.resolve(parameter.children.first)
    outer_nilable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    outer_generic = tree.resolve(outer_nilable.children.first)
    outer_generic.kind.to_s.should eq("GenericType")
    generic_type_guard_text(tree, outer_generic).should eq("Hash(String, Array(Int32?))")
    outer_generic.children.size.should eq(3)
    outer_generic.name.should be_nil
    outer_generic.value.should be_nil
    outer_generic.call_form.should be_nil
    outer_generic.name_span.should be_nil
    outer_generic.path_is_absolute.should be_false
    outer_generic.is_struct.should be_false
    outer_generic.is_abstract.should be_false
    outer_generic.visibility.should be_nil
    outer_generic.end_span.should be_nil

    base = tree.resolve(outer_generic.children.first)
    first_argument = tree.resolve(outer_generic.children[1])
    nested_generic = tree.resolve(outer_generic.children[2])
    base.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    first_argument.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    nested_generic.kind.to_s.should eq("GenericType")
    generic_type_guard_text(tree, base).should eq("Hash")
    generic_type_guard_text(tree, first_argument).should eq("String")
    generic_type_guard_text(tree, nested_generic).should eq("Array(Int32?)")
    nested_generic.children.size.should eq(2)
    tree.resolve(nested_generic.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    nested_nullable = tree.resolve(nested_generic.children.last)
    nested_nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.resolve(nested_nullable.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    result_generic = tree.resolve(signature.children.last)
    result_generic.kind.to_s.should eq("GenericType")
    generic_type_guard_text(tree, result_generic).should eq("Array(String)")
    result_generic.children.size.should eq(2)
  end

  it "admits complete trivia inside generic arguments without widening the outer header" do
    source = "class Box\n  def take(value : Hash(String, # argument comment\n    Array(Int32?)))\n    value\n  end\nend\n"
    result = generic_type_guard_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    outer = tree.nodes.find do |node|
      node.kind.to_s == "GenericType" && generic_type_guard_text(tree, node).starts_with?("Hash(")
    end.not_nil!
    generic_type_guard_text(tree, outer).should eq("Hash(String, # argument comment\n    Array(Int32?))")
    outer.children.size.should eq(3)
  end

  it "rejects a spaced generic opener without publishing a partial tree" do
    source = "class Box\n  def f(value : Array (Int32))\n    value\n  end\nend\n"
    source.bytesize.should eq(61)
    result = generic_type_guard_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    issue.message.should eq("generic type opener must be adjacent to its path")
    range = issue.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(32_i64)
    range.end_byte.should eq(33_i64)
  end

  it "charges nested generic parsing to the existing nesting budget" do
    source = "class Box\n  def take(value : Hash(String, Array(Int32)))\n    value\n  end\nend\n"
    bounded = generic_type_guard_parse(source, AdamasV2::ParseBudget.new(max_nesting: 4))
    bounded.status.should eq(AdamasV2::ParseStatus::Complete), bounded.issue.try(&.message)
    bounded.tree.not_nil!.nodes.count { |node| node.kind.to_s == "GenericType" }.should eq(2)

    limited = generic_type_guard_parse(source, AdamasV2::ParseBudget.new(max_nesting: 3))
    limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    limited.tree.should be_nil
    limited.root.should be_nil
  end

  it "rejects GenericType payload, hidden or reordered arguments, clipped delimiters, and a spaced opener" do
    source = "class Box\n  def take(value : Hash(String, Array(Int32)))\n    value\n  end\nend\n"
    result = generic_type_guard_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    generic = tree.nodes.find { |node| node.kind.to_s == "GenericType" && generic_type_guard_text(tree, node).starts_with?("Hash(") }.not_nil!

    forged_payload = generic_type_guard_clone(generic, generic.children, generic.span, "Hash")
    expect_raises(ArgumentError) { generic_type_guard_replace(tree, forged_payload) }

    hidden_argument = generic_type_guard_clone(generic, generic.children[0...2], generic.span, generic.name)
    expect_raises(ArgumentError) { generic_type_guard_replace(tree, hidden_argument) }

    reordered = [generic.children.first, generic.children.last, generic.children[1]]
    reordered_arguments = generic_type_guard_clone(generic, reordered, generic.span, generic.name)
    expect_raises(ArgumentError) { generic_type_guard_replace(tree, reordered_arguments) }

    clipped = generic_type_guard_clone(
      generic,
      generic.children,
      AdamasV2::SourceSpan.new(tree.revision, generic.span.start_byte, generic.span.end_byte - 1),
      generic.name
    )
    expect_raises(ArgumentError) { generic_type_guard_replace(tree, clipped) }

    gap_error = expect_raises(ArgumentError) { generic_type_guard_forged_spaced_generic }
    gap_error.message.not_nil!.should contain("adjacent")
  end

  it "admits recursive function-parameter types while preserving header and cast boundaries" do
    nullable_admitted_owners = [
      {"nominal field through NilableType", "class Box\n  @items : Array(Int32)?\nend\n"},
      {"getter through NilableType", "class Box\n  getter items : Array(Int32)?\nend\n"},
      {"instance-variable parameter through NilableType", "class Box\n  def f(@items : Array(Int32)?)\n    @items\n  end\nend\n"},
      {"visibility-wrapped method through NilableType", "class Box\n  private def f(values : Array(Int32)?)\n    values\n  end\nend\n"},
      {"direct self-method result through NilableType", "class Box\n  def self.f : Array(Int32)?\n  end\nend\n"},
      {"function result through NilableType", "def f : Array(Int32)?\n  1\nend\n"},
    ]
    nullable_admitted_owners.each do |label, source|
      result = generic_type_guard_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      tree.nodes.count { |node| node.kind.to_s == "GenericType" }.should eq(1), label
      tree.nodes.count { |node| node.kind.nilable_type? }.should eq(1), label
    end

    function_source = "def f(values : Array(Int32)) : Int32\n  1\nend\n"
    function_result = generic_type_guard_parse(function_source)
    function_result.status.should eq(AdamasV2::ParseStatus::Complete), function_result.issue.try(&.message)
    function_tree = function_result.tree.not_nil!
    function = function_tree.nodes.find { |node| node.kind.function_def? && node.name == "f" }.not_nil!
    function.children.size.should eq(2)
    signature = function_tree.resolve(function.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
    signature.children.size.should eq(2)
    parameter = function_tree.resolve(signature.children.first)
    parameter.kind.to_s.should eq("Parameter")
    parameter.name.should eq("values")
    generic = function_tree.resolve(parameter.children.first)
    generic.kind.to_s.should eq("GenericType")
    generic.children.map { |ref| function_tree.resolve(ref).kind.to_s }.should eq(["Path", "Path"])
    generic_type_guard_text(function_tree, generic).should eq("Array(Int32)")

    nilable_root_method_source = "def f : Array(Int32)?\n  1\nend\n"
    nilable_root_method = generic_type_guard_parse(nilable_root_method_source)
    nilable_root_method.status.should eq(AdamasV2::ParseStatus::Complete), nilable_root_method.issue.try(&.message)
    nilable_root_method_tree = nilable_root_method.tree.not_nil!
    method = nilable_root_method_tree.nodes.find do |node|
      node.kind.method_def? && node.name == "f"
    end.not_nil!
    method.children.size.should eq(2)
    signature = nilable_root_method_tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    result_type = nilable_root_method_tree.resolve(signature.children.first)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    result_type.children.size.should eq(1)
    generic_result = nilable_root_method_tree.resolve(result_type.children.first)
    generic_result.kind.to_s.should eq("GenericType")
    String.new(
      nilable_root_method.revision.bytes[generic_result.span.start_byte.to_i...generic_result.span.end_byte.to_i]
    ).should eq("Array(Int32)")
    String.new(
      nilable_root_method.revision.bytes[result_type.span.start_byte.to_i...result_type.span.end_byte.to_i]
    ).should eq("Array(Int32)?")
    nilable_body = nilable_root_method_tree.resolve(method.children.last)
    nilable_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)

    denied_owners = [
      {"nilable cast target through NilableType", "class Box\n  def f(value : Int32)\n    value.as?(Array(Int32)?)\n  end\nend\n"},
    ]
    denied_owners.each do |label, source|
      result = generic_type_guard_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
      result.tree.should be_nil, label
    end
  end

  it "admits an ordinary typed parameter after a header-opening newline" do
    source = "class Box\n  def f(\n    value : Int32)\n    value\n  end\nend\n"
    result = generic_type_guard_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    parameter.name.should eq("value")
    generic_type_guard_text(tree, tree.resolve(parameter.children.first)).should eq("Int32")
    tree.nodes.count { |node| node.kind.to_s == "GenericType" }.should eq(0)
  end

  it "admits a typed generic parameter after a parameter separator newline" do
    source = "class Box\n  def f(first : Int32,\n    second : Array(Int32))\n    second\n  end\nend\n"
    result = generic_type_guard_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(2)
    first = tree.resolve(signature.children[0])
    second = tree.resolve(signature.children[1])
    first.name.should eq("first")
    second.name.should eq("second")
    generic_type_guard_text(tree, tree.resolve(first.children.first)).should eq("Int32")
    generic_type_guard_text(tree, tree.resolve(second.children.first)).should eq("Array(Int32)")
    tree.nodes.count { |node| node.kind.to_s == "GenericType" }.should eq(1)
  end

  it "admits a typed parameter followed by a header-closing newline" do
    source = "class Box\n  def f(x : Int32\n)\n    x\n  end\nend\n"
    result = generic_type_guard_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "f" }.not_nil!
    signature = tree.resolve(method.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    signature.children.size.should eq(1)
    parameter = tree.resolve(signature.children.first)
    parameter.name.should eq("x")
    generic_type_guard_text(tree, tree.resolve(parameter.children.first)).should eq("Int32")
    tree.nodes.count { |node| node.kind.to_s == "GenericType" }.should eq(0)
  end

  it "rejects a standalone FunctionSignature root even when its result type is recursive" do
    source = "(): Array(Int32)?"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("generic-type-guard-forged-signature", "mem://generic-type-guard/forged-signature", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "forged-function-signature")
    nodes = [] of AdamasV2::SyntaxNode
    append = ->(kind : AdamasV2::SyntaxNodeKind, span : AdamasV2::SourceSpan, children : Array(AdamasV2::NodeRef), name : String?) do
      ref = AdamasV2::NodeRef.new(arena, nodes.size.to_i64)
      nodes << AdamasV2::SyntaxNode.new(ref, kind, span, name, nil, children)
      ref
    end
    span = ->(first : Int64, last : Int64) { AdamasV2::SourceSpan.new(revision, first, last) }

    base_segment = append.call(AdamasV2::SyntaxNodeKind::PathSegment, span.call(4_i64, 9_i64), [] of AdamasV2::NodeRef, "Array")
    base_path = append.call(AdamasV2::SyntaxNodeKind::Path, span.call(4_i64, 9_i64), [base_segment], nil)
    argument_segment = append.call(AdamasV2::SyntaxNodeKind::PathSegment, span.call(10_i64, 15_i64), [] of AdamasV2::NodeRef, "Int32")
    argument_path = append.call(AdamasV2::SyntaxNodeKind::Path, span.call(10_i64, 15_i64), [argument_segment], nil)
    generic = append.call(AdamasV2::SyntaxNodeKind.parse("GenericType"), span.call(4_i64, 16_i64), [base_path, argument_path], nil)
    nilable = append.call(AdamasV2::SyntaxNodeKind::NilableType, span.call(4_i64, 17_i64), [generic], nil)
    signature = append.call(AdamasV2::SyntaxNodeKind::FunctionSignature, span.call(0_i64, 17_i64), [nilable], nil)

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, signature, nodes)
    end
  end
end
