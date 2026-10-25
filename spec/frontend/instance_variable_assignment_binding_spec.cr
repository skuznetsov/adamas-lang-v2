require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def ivar_assignment_binding_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("ivar-assignment-binding", "mem://ivar-assignment-binding/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def ivar_assignment_binding_text(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
) : String
  node.span.validate_for!(tree.revision)
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def ivar_assignment_binding_tree!(source : String, label : String) : AdamasV2::SyntaxTree
  result = ivar_assignment_binding_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def ivar_assignment_binding_assignment(
  tree : AdamasV2::SyntaxTree,
  target_name : String,
) : AdamasV2::SyntaxNode
  matches = tree.nodes.select do |node|
    next false unless node.kind.assign? && node.children.size == 2
    target = tree.resolve(node.children.first)
    target.kind.instance_variable? && target.name == target_name
  end
  matches.size.should eq(1), target_name
  matches.first
end

private def ivar_assignment_binding_expect_isolated_outer_local(source : String, label : String) : Nil
  tree = ivar_assignment_binding_tree!(source, label)
  assignment = ivar_assignment_binding_assignment(tree, "@field")
  target = tree.resolve(assignment.children.first)
  value = tree.resolve(assignment.children.last)
  ivar_assignment_binding_text(tree, target).should eq("@field")
  ivar_assignment_binding_text(tree, value).should eq("seed")
  value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  value.call_form.should eq(AdamasV2::CallForm::Implicit)
  ivar_assignment_binding_assert_reference(
    tree,
    source,
    "seed",
    source.rindex("seed").not_nil!,
    AdamasV2::SyntaxNodeKind::Var
  )
end

private def ivar_assignment_binding_reference(
  tree : AdamasV2::SyntaxTree,
  name : String,
  source_start : Int32,
  kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  matches = tree.nodes.select do |node|
    node.kind == kind && node.name == name && node.span.start_byte == source_start.to_i64
  end
  matches.size.should eq(1), "#{name} at byte #{source_start} as #{kind}"
  matches.first
end

private def ivar_assignment_binding_assert_reference(
  tree : AdamasV2::SyntaxTree,
  source : String,
  name : String,
  start_byte : Int32,
  kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  String.new(tree.revision.bytes).should eq(source)
  node = ivar_assignment_binding_reference(tree, name, start_byte, kind)
  ivar_assignment_binding_text(tree, node).should eq(name)
  if kind.call?
    node.call_form.should eq(AdamasV2::CallForm::Implicit)
    node.name_span.should eq(node.span)
    node.children.should be_empty
  else
    node.call_form.should be_nil
    node.name_span.should be_nil
    node.children.should be_empty
  end
  node
end

private def ivar_assignment_binding_replace_reference(
  tree : AdamasV2::SyntaxTree,
  victim : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
  label : String,
) : AdamasV2::SyntaxTree
  SyntaxTreeMutationHelpers.rebase_reachable(tree, label) do |node|
    if node.ref.index == victim.ref.index
      AdamasV2::SyntaxNode.new(
        node.ref,
        kind,
        node.span,
        node.name,
        nil,
        [] of AdamasV2::NodeRef,
        kind.call? ? AdamasV2::CallForm::Implicit : nil,
        kind.call? ? node.span : nil
      )
    else
      node
    end
  end
end

describe "plain instance-variable assignment binding scope" do
  it "isolates a root IVar RHS and then restores the outer local" do
    source = "seed = 1\n@field = seed\nseed\n"
    ivar_assignment_binding_expect_isolated_outer_local(source, "root-prior-local")
  end

  it "isolates a nominal IVar RHS and then restores the nominal local" do
    source = "class Probe\n  seed = 1\n  @field = seed\n  seed\nend\n"
    ivar_assignment_binding_expect_isolated_outer_local(source, "nominal-prior-local")
  end

  it "does not export a local assigned inside an isolated nested IVar RHS" do
    source = "class Probe\n  @field = fresh = 1\n  fresh\nend\n"
    tree = ivar_assignment_binding_tree!(source, "nested-rhs-local")
    assignment = ivar_assignment_binding_assignment(tree, "@field")
    value = tree.resolve(assignment.children.last)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    value.children.size.should eq(2)
    nested_target = tree.resolve(value.children.first)
    nested_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    nested_target.name.should eq("fresh")

    ivar_assignment_binding_assert_reference(
      tree,
      source,
      "fresh",
      source.rindex("fresh").not_nil!,
      AdamasV2::SyntaxNodeKind::Call
    )
  end

  it "isolates an IVar RHS in a root control body and restores its local" do
    control_source = "seed = 1\nif true\n  @field = seed\n  seed\nend\n"
    control_tree = ivar_assignment_binding_tree!(control_source, "control-body")
    control_assignment = ivar_assignment_binding_assignment(control_tree, "@field")
    control_tree.resolve(control_assignment.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    ivar_assignment_binding_assert_reference(
      control_tree,
      control_source,
      "seed",
      control_source.rindex("seed").not_nil!,
      AdamasV2::SyntaxNodeKind::Var
    )
  end

  it "retains method locals in an IVar RHS inside a call block" do
    block_source = <<-CR
      class Probe
        def run
          seed = 1
          values.tap do
            @field = seed
            seed
          end
        end
      end
      CR
    block_tree = ivar_assignment_binding_tree!(block_source, "method-call-block")
    block_assignment = ivar_assignment_binding_assignment(block_tree, "@field")
    block_tree.resolve(block_assignment.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    ivar_assignment_binding_assert_reference(
      block_tree,
      block_source,
      "seed",
      block_source.rindex("seed").not_nil!,
      AdamasV2::SyntaxNodeKind::Var
    )
  end

  it "keeps method and root def local bindings visible to IVar RHS expressions" do
    sources = {
      {
        "method",
        "class Probe\n  def run\n    seed = 1\n    @field = seed\n    seed\n  end\nend\n",
      },
      {
        "root-def",
        "def run\n  seed = 1\n  @field = seed\n  seed\nend\n",
      },
    }

    sources.each do |label, source|
      tree = ivar_assignment_binding_tree!(source, "#{label}-scope")
      assignment = ivar_assignment_binding_assignment(tree, "@field")
      tree.resolve(assignment.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      ivar_assignment_binding_assert_reference(
        tree,
        source,
        "seed",
        source.rindex("seed").not_nil!,
        AdamasV2::SyntaxNodeKind::Var
      )
    end
  end

  it "preserves typed initializer bindings and keeps the postfix condition outside the isolated RHS" do
    typed_source = <<-CR
      class Probe
        seed = 1
        @head : Int32 = seed
        seed
        @tail : Int32 = fresh = 1
        fresh
      end
      CR
    typed_tree = ivar_assignment_binding_tree!(typed_source, "typed-control")
    declarations = typed_tree.nodes.select do |node|
      node.kind.type_declaration? && node.children.size == 3 &&
        typed_tree.resolve(node.children.first).name.in?("@head", "@tail")
    end
    declarations.size.should eq(2)
    head = declarations.find { |node| typed_tree.resolve(node.children.first).name == "@head" }.not_nil!
    typed_tree.resolve(head.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    tail = declarations.find { |node| typed_tree.resolve(node.children.first).name == "@tail" }.not_nil!
    typed_tree.resolve(tail.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    ivar_assignment_binding_assert_reference(
      typed_tree,
      typed_source,
      "fresh",
      typed_source.rindex("fresh").not_nil!,
      AdamasV2::SyntaxNodeKind::Var
    )

    postfix_source = "@field = fresh = 1 if fresh\n"
    postfix_tree = ivar_assignment_binding_tree!(postfix_source, "postfix-condition")
    postfix = postfix_tree.nodes.find(&.kind.if?).not_nil!
    condition = postfix_tree.resolve(postfix.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    condition.name.should eq("fresh")
    condition.call_form.should eq(AdamasV2::CallForm::Implicit)
  end

  it "rejects an outer self-initializer that reaches through a nested IVar write" do
    source = "seed = @field = seed\n"
    result = ivar_assignment_binding_parse(source, "nested-ivar-self-initializer")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
  end

  it "rejects a source-backed Call forged as a read of a bound local in the isolated IVar RHS" do
    source = "class Probe\n  seed = 1\n  @field = seed\nend\n"
    tree = ivar_assignment_binding_tree!(source, "bound-ivar-rhs")
    assignment = ivar_assignment_binding_assignment(tree, "@field")
    victim = tree.resolve(assignment.children.last)
    victim.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    victim.name.should eq("seed")
    victim.call_form.should eq(AdamasV2::CallForm::Implicit)

    error = expect_raises(ArgumentError) do
      ivar_assignment_binding_replace_reference(
        tree,
        victim,
        AdamasV2::SyntaxNodeKind::Var,
        "bound-ivar-rhs-forged-var"
      )
    end
    error.message.not_nil!.should contain("unbound local seed")
  end

  it "rejects a source-backed Call forged over a later read of a retained local" do
    source = "class Probe\n  seed = 1\n  @field = seed\n  seed\nend\n"
    tree = ivar_assignment_binding_tree!(source, "outer-local-restored")
    later_start = source.rindex("seed").not_nil!
    victim = ivar_assignment_binding_reference(
      tree,
      "seed",
      later_start,
      AdamasV2::SyntaxNodeKind::Var
    )

    error = expect_raises(ArgumentError) do
      ivar_assignment_binding_replace_reference(
        tree,
        victim,
        AdamasV2::SyntaxNodeKind::Call,
        "retained-ivar-scope-forged-call"
      )
    end
    error.message.not_nil!.should contain("bound local seed")
  end
end
