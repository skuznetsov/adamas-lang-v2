require "../spec_helper"

private def generic_value_expression_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-value-expression", "mem://generic-value-expression/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def generic_value_expression_text(source : String, node : AdamasV2::SyntaxNode) : String
  String.new(source.to_slice[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def generic_value_expression_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  replacement_ref : AdamasV2::NodeRef? = nil,
  replacement_kind : AdamasV2::SyntaxNodeKind? = nil,
  absolute_path_ref : AdamasV2::NodeRef? = nil,
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map do |node|
    kind = replacement_ref == node.ref ? replacement_kind || node.kind : node.kind
    path_is_absolute = absolute_path_ref == node.ref || node.path_is_absolute
    AdamasV2::SyntaxNode.new(
      node.ref,
      kind,
      node.span,
      node.name,
      node.value,
      node.children,
      node.call_form,
      node.name_span,
      path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span,
      node.integer_literal,
      node.block_parameters,
      node.header_span
    )
  end
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

describe "generic applications as value expressions" do
  it "keeps the result annotation type-owned and parses a bare application as a value" do
    source = "class Probe\n  def value : Set(Int64)\n    Set(Int64)\n  end\nend\n"
    result = generic_value_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    type_application = tree.nodes.find do |node|
      node.kind.to_s == "GenericType" && generic_value_expression_text(source, node) == "Set(Int64)"
    end.not_nil!
    value_application = tree.nodes.find do |node|
      node.kind.to_s == "GenericApplication" && generic_value_expression_text(source, node) == "Set(Int64)"
    end.not_nil!

    type_application.children.size.should eq(2)
    value_application.children.size.should eq(2)
    tree.resolve(value_application.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(value_application.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "keeps a numeric user-type application in a value slot distinct from its type root" do
    source = <<-CR
      class ValueBox
      end
      class Probe
        def value
          ValueBox(128)
        end
      end
      CR
    result = generic_value_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    application = tree.nodes.find do |node|
      node.kind.generic_application? && generic_value_expression_text(source, node) == "ValueBox(128)"
    end.not_nil!
    application.children.size.should eq(2)
    base = tree.resolve(application.children.first)
    base.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    generic_value_expression_text(source, base).should eq("ValueBox")
    number = tree.resolve(application.children.last)
    number.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    number.value.should eq("128")
    number.integer_literal.not_nil!.raw_spelling.should eq("128")
    generic_value_expression_text(source, number).should eq("128")
  end

  it "uses a generic application as the receiver of an ordinary postfix call" do
    source = "class Probe\n  def build : Set(Int64)\n    Set(Int64).new\n  end\nend\n"
    result = generic_value_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    constructor = tree.nodes.find { |node| node.kind.call? && node.name == "new" }.not_nil!
    constructor.call_form.should eq(AdamasV2::CallForm::Receiver)
    constructor.children.size.should eq(1)
    receiver = tree.resolve(constructor.children.first)
    receiver.kind.to_s.should eq("GenericApplication")
    generic_value_expression_text(source, receiver).should eq("Set(Int64)")
  end

  it "allows authenticated local and instance-variable initializer assignments" do
    source = <<-CR
      class Probe
        def build
          names = Set(String).new
          @maps = Hash(String, Array(SyntaxNode)).new
        end
      end
      CR
    result = generic_value_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignments = tree.nodes.select(&.kind.assign?)
    assignments.size.should eq(2)

    names_assignment = assignments.find do |assignment|
      tree.resolve(assignment.children.first).kind.var? && tree.resolve(assignment.children.first).name == "names"
    end.not_nil!
    maps_assignment = assignments.find do |assignment|
      tree.resolve(assignment.children.first).kind.instance_variable? && tree.resolve(assignment.children.first).name == "@maps"
    end.not_nil!

    [names_assignment, maps_assignment].each do |assignment|
      rhs = tree.resolve(assignment.children.last)
      rhs.kind.call?.should be_true
      rhs.call_form.should eq(AdamasV2::CallForm::Receiver)
      receiver = tree.resolve(rhs.children.first)
      receiver.kind.to_s.should eq("GenericApplication")
      generic_value_expression_text(source, receiver).ends_with?("(String)").should be_true if tree.resolve(assignment.children.first).name == "names"
      generic_value_expression_text(source, receiver).should eq("Hash(String, Array(SyntaxNode))") if tree.resolve(assignment.children.first).name == "@maps"
    end
  end

  it "keeps nested nilable type arguments under a value application" do
    source = "class Probe\n  def build\n    Hash(String?, Array(SyntaxNode?)).new\n  end\nend\n"
    result = generic_value_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    application = tree.nodes.find(&.kind.generic_application?).not_nil!
    generic_value_expression_text(source, application).should eq("Hash(String?, Array(SyntaxNode?))")
    application.children.size.should eq(3)
    string_type = tree.resolve(application.children[1])
    string_type.kind.nilable_type?.should be_true
    tree.resolve(string_type.children.first).kind.path?.should be_true
    array_type = tree.resolve(application.children[2])
    array_type.kind.generic_type?.should be_true
    array_argument = tree.resolve(array_type.children.last)
    array_argument.kind.nilable_type?.should be_true
    tree.resolve(array_argument.children.first).kind.path?.should be_true
  end

  it "allows measured generic applications in positional call arguments and postfix chains" do
    source = <<-CR
      class Probe
        def value
          consume(Set(Int64), Hash(Int64, Array(SyntaxNode)))
          Set(Int64).new(1, 2)[0].to_s
        end
      end
      CR
    result = generic_value_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    consume = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    consume.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    consume.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["GenericApplication", "GenericApplication"])
    applications = consume.children.map { |ref| tree.resolve(ref) }
    generic_value_expression_text(source, applications[0]).should eq("Set(Int64)")
    generic_value_expression_text(source, applications[1]).should eq("Hash(Int64, Array(SyntaxNode))")
    tree.nodes.any? { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::IndexRead }.should be_true
  end

  it "keeps generic applications inside authenticated method-owned block expressions" do
    source = <<-CR
      class Probe
        def value
          runner.with_block do
            Set(Int64).new
          end
        end
      end
      CR
    result = generic_value_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    application = tree.nodes.find { |node| node.kind.to_s == "GenericApplication" }.not_nil!
    generic_value_expression_text(source, application).should eq("Set(Int64)")
    block = tree.nodes.find(&.kind.block?).not_nil!
    block_value = tree.resolve(block.children.first)
    block_value.kind.call?.should be_true
    tree.resolve(block_value.children.first).kind.to_s.should eq("GenericApplication")
  end

  it "allows a generic receiver to retain an ordinary attached block" do
    source = <<-CR
      class Probe
        def value
          Set(Int64).new do
            1
          end
        end
      end
      CR
    result = generic_value_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call_with_block = tree.nodes.find(&.kind.call_with_block?).not_nil!
    call = tree.resolve(call_with_block.children.first)
    call.call_form.should eq(AdamasV2::CallForm::Receiver)
    tree.resolve(call.children.first).kind.to_s.should eq("GenericApplication")
  end

  it "preserves lowercase parenthesized calls as ordinary calls" do
    source = "class Probe\n  def value\n    items(String)\n  end\nend\n"
    result = generic_value_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.name == "items" }.not_nil!
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.size.should eq(1)
    tree.resolve(call.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
  end

  it "admits a top-level generic application as an ordinary source expression" do
    source = "Set(Int64)\n"
    result = generic_value_expression_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    applications = tree.nodes.select(&.kind.generic_application?)
    applications.size.should eq(1)
    generic_value_expression_text(source, applications.first).should eq("Set(Int64)")
  end

  it "rejects type/value node-kind substitution and forged absolute generic bases" do
    source = "class Probe\n  def value : Set(Int64)\n    Set(Int64)\n  end\nend\n"
    result = generic_value_expression_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    type_application = tree.nodes.find(&.kind.generic_type?).not_nil!
    value_application = tree.nodes.find(&.kind.generic_application?).not_nil!

    type_as_value = expect_raises(ArgumentError) do
      generic_value_expression_rebuild_tree(
        tree,
        type_application.ref,
        AdamasV2::SyntaxNodeKind::GenericApplication
      )
    end
    type_as_value.message.not_nil!.should_not be_empty

    value_as_type = expect_raises(ArgumentError) do
      generic_value_expression_rebuild_tree(
        tree,
        value_application.ref,
        AdamasV2::SyntaxNodeKind::GenericType
      )
    end
    value_as_type.message.not_nil!.should_not be_empty

    base = tree.resolve(value_application.children.first)
    expect_raises(ArgumentError) do
      generic_value_expression_rebuild_tree(tree, absolute_path_ref: base.ref)
    end
  end
end
