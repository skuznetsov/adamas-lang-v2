require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def proc_common_expression_parse(source : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("proc-common-expression", "mem://proc-common-expression/red", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def proc_common_expression_copy(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  name : String? = node.name,
  children : Array(AdamasV2::NodeRef) = node.children,
  call_form : AdamasV2::CallForm? = node.call_form,
  name_span : AdamasV2::SourceSpan? = node.name_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    node.span,
    name,
    node.value,
    children,
    call_form,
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
    node.external_parameter_name,
    node.float_literal,
    regex_options: node.regex_options,
  )
end

describe "common expressions in Proc bodies" do
  it "admits a Case in the same source slot at root and in a Proc body" do
    case_source = "case 1\nwhen 1\n2\nelse\n3\nend"
    proc_source = "-> do\n#{case_source}\nend\n"

    {
      {"root", case_source},
      {"proc", proc_source},
    }.each do |label, source|
      revision, result = proc_common_expression_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      result.issue.should be_nil

      next unless label == "proc"

      tree = result.tree.not_nil!
      proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
      body = tree.resolve(proc_literal.children.last)
      body.kind.proc_literal_body?.should be_true
      case_node = tree.nodes.find(&.kind.case?).not_nil!
      text = String.new(revision.bytes[case_node.span.start_byte.to_i...case_node.span.end_byte.to_i])
      text.should eq(case_source)
      owner = tree.nodes.find { |node| node.children.includes?(case_node.ref) }.not_nil!
      owner.ref.should eq(body.ref)
    end
  end

  it "admits selected shared literal and range roots in a Proc body" do
    source = "-> do\n\"text\"\n:ready\n1..2\n{1, \"tuple\"}\nend\n"
    _revision, result = proc_common_expression_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    body.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq([
      "StringLiteral", "SymbolLiteral", "RangeLiteral", "TupleLiteral",
    ])
  end

  it "rejects source-backed Case children in the wrong semantic slots inside a Proc" do
    source = "-> do\ncase 1\nwhen 1\n2\nelse\n3\nend\nend\n"
    _revision, result = proc_common_expression_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    when_arm = tree.nodes.find(&.kind.when_arm?).not_nil!
    when_body = tree.resolve(when_arm.children[1])

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "proc-case-wrong-child-role") do |node|
        if node.ref == case_node.ref
          children = node.children.dup
          children[1] = when_body.ref
          proc_common_expression_copy(node, children: children)
        else
          node
        end
      end
    end
    error.message.not_nil!.should eq("Case requires one or more ordered WhenArm children and an optional final ElseArm")
  end

  it "keeps assignment targets source-owned in a Proc Case body" do
    source = "-> do\ncase 1\nwhen 1\nvalue = 3\nend\nend\n"
    _revision, result = proc_common_expression_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    target = tree.resolve(assignment.children.first)
    target.kind.var?.should be_true
    target.name.should eq("value")

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "proc-case-assignment-call-target") do |node|
        if node.ref == target.ref
          proc_common_expression_copy(
            node,
            kind: AdamasV2::SyntaxNodeKind::Call,
            call_form: AdamasV2::CallForm::Implicit,
            name_span: node.span,
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Assign nodes require a source-owned variable target")
  end

  it "retains bound-local classification in a Proc Case subject and body" do
    source = "->(item : Int32) do\ncase item\nwhen 1\nitem\nend\nend\n"
    _revision, result = proc_common_expression_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    local = tree.nodes.select { |node| node.kind.var? && node.name == "item" }
      .max_by(&.span.start_byte).not_nil!
    local.span.start_byte.should be > source.index("case").not_nil!.to_i64

    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "proc-case-bound-local-call") do |node|
        if node.ref == local.ref
          proc_common_expression_copy(
            node,
            kind: AdamasV2::SyntaxNodeKind::Call,
            call_form: AdamasV2::CallForm::Implicit,
            name_span: node.span,
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("implicit Call for bound local item must be a Var")
  end

  it "rejects foreign arena links through the public SyntaxTree constructor" do
    source = "-> do\ncase 1\nwhen 1\n2\nend\nend\n"
    _revision, result = proc_common_expression_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.proc_literal_body?).not_nil!
    case_node = tree.resolve(body.children.first)
    foreign = AdamasV2::NodeRef.new(
      AdamasV2::ArenaId.create(tree.revision, "proc-case-foreign-arena"),
      case_node.ref.index,
    )
    invalid_nodes = tree.nodes.dup
    invalid_nodes[body.ref.index.to_i32] = proc_common_expression_copy(
      body,
      children: [foreign],
    )

    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, invalid_nodes)
    end
  end
end
