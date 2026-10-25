require "../spec_helper"

private def generic_initializer_expression_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("generic-initializer-expression-role", "mem://generic-initializer-expression-role/spec", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def generic_initializer_expression_text(source : String, node : AdamasV2::SyntaxNode) : String
  String.new(source.to_slice[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def generic_initializer_expression_rebuild_tree_with_children(
  tree : AdamasV2::SyntaxTree,
  replacement_ref : AdamasV2::NodeRef,
  replacement_children : Array(AdamasV2::NodeRef),
) : AdamasV2::SyntaxTree
  nodes = tree.nodes.map do |node|
    children = node.ref == replacement_ref ? replacement_children : node.children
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
      node.external_parameter_name
    )
  end
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
end

describe "generic initializer expression roles" do
  it "admits argument-taking generic receiver constructors in local and instance initializers" do
    source = <<-CR
      class Probe
        def build
          local = Atomic(UInt32).new(UNLOCKED)
          @word = Atomic(UInt32).new(UNLOCKED)
        end
      end
      CR
    result = generic_initializer_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignments = tree.nodes.select(&.kind.assign?)
    assignments.size.should eq(2)

    assignments.each do |assignment|
      rhs = tree.resolve(assignment.children.last)
      rhs.kind.call?.should be_true
      rhs.name.should eq("new")
      rhs.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
      rhs.children.size.should eq(2)

      receiver = tree.resolve(rhs.children.first)
      receiver.kind.generic_application?.should be_true
      generic_initializer_expression_text(source, receiver).should eq("Atomic(UInt32)")
      argument = tree.resolve(rhs.children.last)
      argument.kind.path?.should be_true
      generic_initializer_expression_text(source, argument).should eq("UNLOCKED")
    end
  end

  it "admits an argument-taking constructor beneath a nested receiver chain" do
    source = <<-CR
      class Probe
        def build
          @word = Atomic(UInt32).new(UNLOCKED).load
        end
      end
      CR
    result = generic_initializer_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    outer_call = tree.resolve(assignment.children.last)
    outer_call.kind.call?.should be_true
    outer_call.name.should eq("load")
    outer_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    outer_call.children.size.should eq(1)

    constructor = tree.resolve(outer_call.children.first)
    constructor.kind.call?.should be_true
    constructor.name.should eq("new")
    constructor.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    receiver = tree.resolve(constructor.children.first)
    receiver.kind.generic_application?.should be_true
    generic_initializer_expression_text(source, receiver).should eq("Atomic(UInt32)")
  end

  it "retains zero-argument initializer and positional-call controls" do
    source = <<-CR
      class Probe
        def build
          names = Set(String).new
          consume(Set(Int64))
        end
      end
      CR
    result = generic_initializer_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    constructor = tree.resolve(assignment.children.last)
    constructor.kind.call?.should be_true
    constructor.call_form.should eq(AdamasV2::CallForm::Receiver)
    tree.resolve(constructor.children.first).kind.generic_application?.should be_true

    consume = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    consume.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    tree.resolve(consume.children.first).kind.generic_application?.should be_true
  end

  it "rejects malformed generic delimiters rather than publishing an unsupported tree" do
    source = "class Probe\n  def build\n    @word = Atomic(UInt32.new(UNLOCKED)\n  end\nend\n"
    result = generic_initializer_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
  end

  it "admits a root generic application as an ordinary value expression" do
    source = "Atomic(UInt32)\n"
    result = generic_initializer_expression_parse(source)

    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    applications = tree.nodes.select(&.kind.generic_application?)
    applications.size.should eq(1)
    generic_initializer_expression_text(source, applications.first).should eq("Atomic(UInt32)")
  end

  it "rejects a forged assignment edge that reparents a generic receiver" do
    source = "class Probe\n  def build\n    @word = Atomic(UInt32).new(UNLOCKED)\n  end\nend\n"
    result = generic_initializer_expression_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    application = tree.nodes.find(&.kind.generic_application?).not_nil!
    forged_children = [assignment.children.first, application.ref]

    error = expect_raises(ArgumentError) do
      generic_initializer_expression_rebuild_tree_with_children(tree, assignment.ref, forged_children)
    end
    error.message.not_nil!.should_not be_empty
  end
end
