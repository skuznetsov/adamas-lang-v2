require "../spec_helper"

private def assignment_rhs_call_block_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("assignment-rhs-call-block", "mem://assignment-rhs-call-block/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def assignment_rhs_call_block_rebuild_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(tree.revision, label)
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    rebuilt = AdamasV2::SyntaxNode.new(
      ref,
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
      node.header_span
    )
    yield rebuilt
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

private def assignment_rhs_call_block_copy_node(
  node : AdamasV2::SyntaxNode,
  name : String? = nil,
  end_span : AdamasV2::SourceSpan? = nil,
  clear_end_span : Bool = false,
) : AdamasV2::SyntaxNode
  copied_name = name || node.name
  copied_end_span = clear_end_span ? nil : (end_span || node.end_span)
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    node.span,
    copied_name,
    node.value,
    node.children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    copied_end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def assignment_rhs_call_block_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def assignment_rhs_call_block_complete!(source : String, label : String) : AdamasV2::ParseResult
  result = assignment_rhs_call_block_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.should_not be_nil
  result
end

private def assignment_rhs_call_block_assert_assignment!(
  result : AdamasV2::ParseResult,
  target_kind : AdamasV2::SyntaxNodeKind,
  target_name : String,
  call_form : AdamasV2::CallForm,
  call_name : String,
  parameter_name : String,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  assignments = tree.nodes.select(&.kind.assign?)
  assignments.size.should eq(1)
  assignment = assignments.first
  assignment.children.size.should eq(2)

  target = tree.resolve(assignment.children.first)
  target.kind.should eq(target_kind)
  target.name.should eq(target_name)

  value = tree.resolve(assignment.children.last)
  value.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
  value.children.size.should eq(2)
  call = tree.resolve(value.children.first)
  call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  call.call_form.should eq(call_form)
  call.name.should eq(call_name)
  if call_form == AdamasV2::CallForm::Implicit
    call.children.should be_empty
  else
    call.children.size.should eq(1)
  end

  block = tree.resolve(value.children.last)
  block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
  block.block_parameters.map(&.name).should eq([parameter_name])
  block.end_span.should_not be_nil
  block.children.size.should eq(1)
  body = tree.resolve(block.children.first)
  body.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  body.name.should eq(parameter_name)
  assignment
end

private def assignment_rhs_call_block_assert_postfix!(
  result : AdamasV2::ParseResult,
  keyword : String,
  target_kind : AdamasV2::SyntaxNodeKind,
  target_name : String,
  call_form : AdamasV2::CallForm,
  call_name : String,
) : Nil
  tree = result.tree.not_nil!
  control_kind = keyword == "unless" ? AdamasV2::SyntaxNodeKind::Unless : AdamasV2::SyntaxNodeKind::If
  controls = tree.nodes.select(&.kind.==(control_kind))
  controls.size.should eq(1)
  control = controls.first
  control.children.size.should eq(3)

  condition = tree.resolve(control.children[0])
  condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  condition.name.should eq("enabled")

  assignment = tree.resolve(control.children[1])
  assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
  assignment.children.size.should eq(2)
  target = tree.resolve(assignment.children.first)
  target.kind.should eq(target_kind)
  target.name.should eq(target_name)

  value = tree.resolve(assignment.children.last)
  value.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
  call = tree.resolve(value.children.first)
  call.call_form.should eq(call_form)
  call.name.should eq(call_name)
  nop = tree.resolve(control.children[2])
  nop.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
end

private def assignment_rhs_call_block_assert_scalar_postfix!(
  result : AdamasV2::ParseResult,
  keyword : String,
  target_kind : AdamasV2::SyntaxNodeKind,
  target_name : String,
) : Nil
  tree = result.tree.not_nil!
  control_kind = keyword == "unless" ? AdamasV2::SyntaxNodeKind::Unless : AdamasV2::SyntaxNodeKind::If
  controls = tree.nodes.select(&.kind.==(control_kind))
  controls.size.should eq(1)
  control = controls.first
  control.children.size.should eq(3)

  condition = tree.resolve(control.children[0])
  condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  condition.name.should eq("enabled")

  assignment = tree.resolve(control.children[1])
  assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
  assignment.children.size.should eq(2)
  target = tree.resolve(assignment.children.first)
  target.kind.should eq(target_kind)
  target.name.should eq(target_name)
  value = tree.resolve(assignment.children.last)
  value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  String.new(result.revision.bytes[value.span.start_byte.to_i...value.span.end_byte.to_i]).should eq("1")

  nop = tree.resolve(control.children[2])
  nop.kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
end

describe "ordinary assignment RHS call-block grammar" do
  it "keeps receiver call-block assignment to a local" do
    local_source = "class AssignmentRhsReceiverLocal\n def run(items)\n  result = items.each do |item|\n   item\n  end\n end\nend\n"
    local = assignment_rhs_call_block_complete!(local_source, "local-receiver-block")
    assignment_rhs_call_block_assert_assignment!(
      local,
      AdamasV2::SyntaxNodeKind::Var,
      "result",
      AdamasV2::CallForm::Receiver,
      "each",
      "item"
    )
  end

  it "admits receiver call-block assignment to an instance variable" do
    ivar_source = "class AssignmentRhsReceiverIvar\n def run(items)\n  @result = items.each do |item|\n   item\n  end\n end\nend\n"
    ivar = assignment_rhs_call_block_complete!(ivar_source, "ivar-receiver-block")
    assignment_rhs_call_block_assert_assignment!(
      ivar,
      AdamasV2::SyntaxNodeKind::InstanceVariable,
      "@result",
      AdamasV2::CallForm::Receiver,
      "each",
      "item"
    )
  end

  it "admits a childless implicit call-block assignment to a local" do
    local_source = "class AssignmentRhsImplicitLocal\n def run\n  result = compute do |item|\n   item\n  end\n end\nend\n"
    local = assignment_rhs_call_block_complete!(local_source, "local-implicit-block")
    assignment_rhs_call_block_assert_assignment!(
      local,
      AdamasV2::SyntaxNodeKind::Var,
      "result",
      AdamasV2::CallForm::Implicit,
      "compute",
      "item"
    )
  end

  it "admits a childless implicit call-block assignment to an instance variable" do
    ivar_source = "class AssignmentRhsImplicitIvar\n def run\n  @result = compute do |item|\n   item\n  end\n end\nend\n"
    ivar = assignment_rhs_call_block_complete!(ivar_source, "ivar-implicit-block")
    assignment_rhs_call_block_assert_assignment!(
      ivar,
      AdamasV2::SyntaxNodeKind::InstanceVariable,
      "@result",
      AdamasV2::CallForm::Implicit,
      "compute",
      "item"
    )
  end

  it "wraps a local receiver block assignment in postfix if" do
    local_source = "class AssignmentRhsPostfixLocal\n def run(items, enabled)\n  result = items.each do |item|\n   item\n  end if enabled\n end\nend\n"
    local = assignment_rhs_call_block_complete!(local_source, "local-postfix-if")
    assignment_rhs_call_block_assert_postfix!(
      local,
      "if",
      AdamasV2::SyntaxNodeKind::Var,
      "result",
      AdamasV2::CallForm::Receiver,
      "each"
    )
  end

  it "wraps an instance-variable implicit block assignment in postfix unless" do
    ivar_source = "class AssignmentRhsPostfixIvar\n def run(enabled)\n  @result = compute do |item|\n   item\n  end unless enabled\n end\nend\n"
    ivar = assignment_rhs_call_block_complete!(ivar_source, "ivar-postfix-unless")
    assignment_rhs_call_block_assert_postfix!(
      ivar,
      "unless",
      AdamasV2::SyntaxNodeKind::InstanceVariable,
      "@result",
      AdamasV2::CallForm::Implicit,
      "compute"
    )
  end

  it "wraps an ordinary scalar local assignment in postfix if" do
    source = "class AssignmentRhsScalarPostfixLocal\n def run(enabled)\n  result = 1 if enabled\n end\nend\n"
    result = assignment_rhs_call_block_complete!(source, "scalar-local-postfix-if")
    assignment_rhs_call_block_assert_scalar_postfix!(
      result,
      "if",
      AdamasV2::SyntaxNodeKind::Var,
      "result"
    )
  end

  it "wraps an ordinary instance-variable scalar assignment in postfix unless" do
    source = "class AssignmentRhsScalarPostfixIvar\n def run(enabled)\n  @result = 1 unless enabled\n end\nend\n"
    result = assignment_rhs_call_block_complete!(source, "scalar-ivar-postfix-unless")
    assignment_rhs_call_block_assert_scalar_postfix!(
      result,
      "unless",
      AdamasV2::SyntaxNodeKind::InstanceVariable,
      "@result"
    )
  end

  it "keeps an explicit if expression on the assignment RHS" do
    source = "class AssignmentRhsExplicitIf\n def self.run(enabled : Bool) : Int32\n  result = if enabled\n   1\n  else\n   2\n  end\n end\nend\n"
    result = assignment_rhs_call_block_complete!(source, "explicit-rhs-if")
    tree = result.tree.not_nil!
    assignments = tree.nodes.select(&.kind.assign?)
    assignments.size.should eq(1)
    assignment = assignments.first
    tree.resolve(assignment.children.first).name.should eq("result")
    tree.resolve(assignment.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::If)
  end

  it "scopes a fresh block parameter and restores a shadowed outer local" do
    fresh_source = "class AssignmentRhsFreshScope\n def run(values)\n  result = values.each do |fresh|\n   fresh\n  end\n  fresh\n end\nend\n"
    fresh = assignment_rhs_call_block_complete!(fresh_source, "fresh-parameter-scope")
    fresh_tree = fresh.tree.not_nil!
    fresh_block = fresh_tree.nodes.find(&.kind.block?).not_nil!
    fresh_body = fresh_tree.resolve(fresh_block.children.first)
    fresh_body.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    fresh_body.name.should eq("fresh")
    after_fresh = fresh_tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit &&
        node.name == "fresh" && node.span.start_byte > fresh_block.end_span.not_nil!.end_byte
    end.not_nil!
    after_fresh.name.should eq("fresh")

    shadow_source = "class AssignmentRhsShadowScope\n def run(values)\n  outer = 1\n  result = values.each do |outer|\n   outer\n  end\n  outer\n end\nend\n"
    shadow = assignment_rhs_call_block_complete!(shadow_source, "shadowed-outer-scope")
    shadow_tree = shadow.tree.not_nil!
    shadow_block = shadow_tree.nodes.find(&.kind.block?).not_nil!
    shadow_body = shadow_tree.resolve(shadow_block.children.first)
    shadow_body.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    shadow_body.name.should eq("outer")
    after_shadow = shadow_tree.nodes.find do |node|
      node.kind.var? && node.name == "outer" && node.span.start_byte > shadow_block.end_span.not_nil!.end_byte
    end.not_nil!
    after_shadow.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  end

  it "rejects a missing block end without publishing a partial tree" do
    source = "class AssignmentRhsMissingEnd\n def run(items)\n  result = items.each do |item|\n   item\n"
    result = assignment_rhs_call_block_parse(source, "missing-block-end")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnexpectedToken)
    issue.range.start_byte.should eq(result.revision.byte_size)
    issue.range.end_byte.should eq(result.revision.byte_size)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "keeps implicit call source and block closing spans authenticated in public trees" do
    source = "class AssignmentRhsForgedImplicit\n def run\n  compute do |item|\n   item\n  end\n end\nend\n"
    result = assignment_rhs_call_block_complete!(source, "implicit-call-tree-control")
    tree = result.tree.not_nil!
    call = tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Implicit && node.name == "compute"
    end.not_nil!
    call.children.should be_empty
    assignment_rhs_call_block_text(result, call.name_span.not_nil!).should eq("compute")
    block = tree.nodes.find(&.kind.block?).not_nil!
    closing = block.end_span.not_nil!
    assignment_rhs_call_block_text(result, closing).should eq("end")
    wrapper = tree.nodes.find(&.kind.==(AdamasV2::SyntaxNodeKind::CallWithBlock)).not_nil!
    wrapper.children.size.should eq(2)
    tree.resolve(wrapper.children.first).ref.index.should eq(call.ref.index)
    tree.resolve(wrapper.children.last).ref.index.should eq(block.ref.index)

    # Rebuilding without changes proves the source-shaped public tree is the control.
    unchanged = assignment_rhs_call_block_rebuild_tree(tree, "implicit-call-tree-control-copy") do |node|
      node
    end
    unchanged.root.index.should eq(unchanged.nodes.size.to_i64 - 1)

    expect_raises(ArgumentError) do
      assignment_rhs_call_block_rebuild_tree(tree, "forged-implicit-call-source") do |node|
        if node.ref.index == call.ref.index
          assignment_rhs_call_block_copy_node(node, name: "compose")
        else
          node
        end
      end
    end

    expect_raises(ArgumentError) do
      assignment_rhs_call_block_rebuild_tree(tree, "missing-implicit-block-close") do |node|
        if node.ref.index == block.ref.index
          assignment_rhs_call_block_copy_node(node, clear_end_span: true)
        else
          node
        end
      end
    end

    shortened_close = AdamasV2::SourceSpan.new(result.revision, closing.start_byte + 1, closing.end_byte)
    expect_raises(ArgumentError) do
      assignment_rhs_call_block_rebuild_tree(tree, "altered-implicit-block-close") do |node|
        if node.ref.index == block.ref.index
          assignment_rhs_call_block_copy_node(node, end_span: shortened_close)
        else
          node
        end
      end
    end
  end

  it "preserves local self-initialization rejection before parsing the RHS" do
    source = "class AssignmentRhsSelfInitialization\n def run\n  value = value\n end\nend\n"
    result = assignment_rhs_call_block_parse(source, "self-initialization")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    result.tree.should be_nil
    result.root.should be_nil
  end
end
