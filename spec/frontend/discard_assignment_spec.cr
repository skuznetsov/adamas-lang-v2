require "../spec_helper"
require "./syntax_tree_mutation_helpers"

private def discard_assignment_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("discard-assignment", "mem://discard-assignment/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def discard_assignment_complete!(source : String, label : String) : AdamasV2::ParseResult
  result = discard_assignment_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.root.should_not be_nil
  result.tree.should_not be_nil
  result
end

# Crystal parses these sources and refuses the value `_` only later.
private def discard_assignment_unsupported!(source : String, label : String, message : String) : Nil
  result = discard_assignment_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
  result.issue.not_nil!.message.should eq(message), label
  result.root.should be_nil
  result.tree.should be_nil
end

private def discard_assignment_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "discard assignment targets" do
  it "publishes a scalar discard as a nameless target-only leaf" do
    source = "_ = 1\n"
    result = discard_assignment_complete!(source, "scalar")
    tree = result.tree.not_nil!
    assignments = tree.nodes.select(&.kind.assign?)
    assignments.size.should eq(1)

    assignment = assignments.first
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children.first)
    target.kind.to_s.should eq("DiscardTarget")
    target.name.should be_nil
    target.value.should be_nil
    target.children.should be_empty
    discard_assignment_text(result, target.span).should eq("_")
    discard_assignment_text(result, tree.resolve(assignment.children.last).span).should eq("1")
    discard_assignment_text(result, assignment.span).should eq("_ = 1")
    tree.nodes.none? { |node| node.kind.var? && node.name == "_" }.should be_true
  end

  it "keeps mixed and repeated discards in their exact multi-assignment target slots" do
    source = "_, value = 1, 2\n_, _ = 3, 4\nvalue\n"
    result = discard_assignment_complete!(source, "multi")
    tree = result.tree.not_nil!
    assignments = tree.nodes.select(&.kind.multi_assign?).sort_by(&.span.start_byte)
    assignments.size.should eq(2)

    mixed = assignments[0]
    mixed_layout = mixed.multi_assignment_layout.not_nil!
    mixed_layout.target_count.should eq(2)
    mixed_targets = mixed.children[0...mixed_layout.target_count].map { |ref| tree.resolve(ref) }
    mixed_targets.map(&.kind.to_s).should eq(["DiscardTarget", "Var"])
    mixed_targets.map(&.name).should eq([nil, "value"])
    discard_assignment_text(result, mixed_targets.first.span).should eq("_")
    discard_assignment_text(result, tree.resolve(mixed.children[2]).span).should eq("1")
    discard_assignment_text(result, tree.resolve(mixed.children[3]).span).should eq("2")

    repeated = assignments[1]
    repeated_layout = repeated.multi_assignment_layout.not_nil!
    repeated_layout.target_count.should eq(2)
    repeated_targets = repeated.children[0...repeated_layout.target_count].map { |ref| tree.resolve(ref) }
    repeated_targets.map(&.kind.to_s).should eq(["DiscardTarget", "DiscardTarget"])
    repeated_targets.each do |target|
      target.name.should be_nil
      target.children.should be_empty
      discard_assignment_text(result, target.span).should eq("_")
    end
    tree.nodes.none? { |node| node.kind.var? && node.name == "_" }.should be_true
  end

  it "preserves discard assignment values in nested and postfix expression contexts" do
    source = "_ = local = call()\nresult = (_ = rhs)\npostfix = (_ = call()).to_s\n_ = if ready\n  1\nelse\n  2\nend\n"
    result = discard_assignment_complete!(source, "expression-values")
    tree = result.tree.not_nil!
    discards = tree.nodes.select { |node| node.kind.to_s == "DiscardTarget" }
    discards.size.should eq(4)
    discards.each do |target|
      target.name.should be_nil
      target.children.should be_empty
      discard_assignment_text(result, target.span).should eq("_")
    end
    tree.nodes.none? { |node| node.kind.var? && node.name == "_" }.should be_true
    chained_assignment = tree.nodes.find do |node|
      node.kind.assign? && discard_assignment_text(result, node.span) == "_ = local = call()"
    end
    chained_assignment.should_not be_nil

    outer = tree.nodes.find do |node|
      node.kind.assign? && discard_assignment_text(result, node.span) == "result = (_ = rhs)"
    end
    outer.should_not be_nil
    outer = outer.not_nil!
    outer_target = tree.resolve(outer.children.first)
    outer_target.kind.var?.should be_true
    outer_target.name.should eq("result")
    grouped_value = tree.resolve(outer.children.last)
    grouped_value.kind.expressions_paren?.should be_true
    inner = tree.resolve(grouped_value.children.first)
    inner.kind.assign?.should be_true
    tree.resolve(inner.children.first).kind.to_s.should eq("DiscardTarget")
    tree.resolve(inner.children.last).kind.call?.should be_true

    if_statement = tree.nodes.find do |node|
      node.kind.if? && discard_assignment_text(result, node.span) == "if ready\n  1\nelse\n  2\nend"
    end
    if_statement.should_not be_nil
    tree.nodes.any? do |node|
      node.kind.assign? && discard_assignment_text(result, node.span) == "_ = if ready\n  1\nelse\n  2\nend"
    end.should be_true
  end

  it "keeps postfix control around the complete discard assignment" do
    source = "_ = work() if ready\n"
    result = discard_assignment_complete!(source, "postfix-control")
    tree = result.tree.not_nil!
    conditional = tree.nodes.find { |node| node.kind.if? }
    conditional.should_not be_nil
    conditional = conditional.not_nil!
    discard_assignment_text(result, conditional.span).should eq("_ = work() if ready")
    body_assignment = tree.nodes.find do |node|
      node.kind.assign? && discard_assignment_text(result, node.span) == "_ = work()"
    end
    body_assignment.should_not be_nil
    body_assignment = body_assignment.not_nil!
    tree.resolve(body_assignment.children.first).kind.to_s.should eq("DiscardTarget")
    tree.resolve(body_assignment.children.last).kind.call?.should be_true
    conditional.children.any? { |ref| tree.resolve(ref).ref == body_assignment.ref }.should be_true
  end

  it "keeps postfix unless around the complete discard assignment" do
    source = "_ = work() unless ready\n"
    result = discard_assignment_complete!(source, "postfix-unless")
    tree = result.tree.not_nil!
    conditional = tree.nodes.find { |node| node.kind.unless? }
    conditional.should_not be_nil
    conditional = conditional.not_nil!
    discard_assignment_text(result, conditional.span).should eq("_ = work() unless ready")
    body_assignment = tree.nodes.find do |node|
      node.kind.assign? && discard_assignment_text(result, node.span) == "_ = work()"
    end
    body_assignment.should_not be_nil
    body_assignment = body_assignment.not_nil!
    tree.resolve(body_assignment.children.first).kind.to_s.should eq("DiscardTarget")
    tree.resolve(body_assignment.children.last).kind.call?.should be_true
    conditional.children.any? { |ref| tree.resolve(ref).ref == body_assignment.ref }.should be_true
  end

  it "supports a mixed discard multi-assignment with a call RHS in a method body" do
    source = "def compare\n  if ready\n    _, success = @word.compare_and_set(1, 2)\n    success\n  else\n    false\n  end\nend\n"
    result = discard_assignment_complete!(source, "method-mixed-multi")
    tree = result.tree.not_nil!
    multi = tree.nodes.find(&.kind.multi_assign?)
    multi.should_not be_nil
    multi = multi.not_nil!
    layout = multi.multi_assignment_layout.not_nil!
    layout.target_count.should eq(2)
    tree.resolve(multi.children[0]).kind.to_s.should eq("DiscardTarget")
    success = tree.resolve(multi.children[1])
    success.kind.var?.should be_true
    success.name.should eq("success")
    tree.resolve(multi.children[2]).kind.call?.should be_true
    conditional = tree.nodes.find(&.kind.if?)
    conditional.should_not be_nil
    conditional = conditional.not_nil!
    body = tree.resolve(conditional.children[1])
    body.children.any? { |ref| tree.resolve(ref).ref == multi.ref }.should be_true
    body.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::MultiAssign,
      AdamasV2::SyntaxNodeKind::Var,
    ])
  end

  it "does not make a discard readable as a bare expression" do
    discard_assignment_unsupported!("_\n", "bare-read", "'_' as a value is outside the parser slice")
  end

  it "does not make a discard readable as an assignment value" do
    discard_assignment_unsupported!("value = _\n", "rhs-read", "'_' as a value is outside the parser slice")
  end

  it "refuses a discard target in compound addition" do
    discard_assignment_unsupported!("_ += 1\n", "compound-plus", "compound assignment to '_' is outside the parser slice")
  end

  it "refuses a discard target in compound logical or" do
    discard_assignment_unsupported!("_ ||= true\n", "compound-or", "compound assignment to '_' is outside the parser slice")
  end

  it "refuses a discard target in compound logical and" do
    discard_assignment_unsupported!("_ &&= true\n", "compound-and", "compound assignment to '_' is outside the parser slice")
  end

  it "does not admit a parenthesized discard as an assignment target" do
    discard_assignment_unsupported!("(_) = 1\n", "parenthesized-lhs", "'_' as a value is outside the parser slice")
  end

  it "rejects a forged discard with binding metadata" do
    result = discard_assignment_complete!("_ = 1\n", "forged-discard-name")
    tree = result.tree.not_nil!
    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "forged-discard-name") do |node|
        if node.kind.to_s == "DiscardTarget"
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            node.span,
            "_",
            node.value,
            node.children,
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
            node.external_parameter_name,
            node.float_literal
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.includes?("DiscardTarget").should be_true
  end

  it "rejects a discard whose span points at another source token" do
    result = discard_assignment_complete!("_ = 1\n", "forged-discard-span")
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    value_span = tree.resolve(assignment.children.last).span
    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "forged-discard-span") do |node|
        if node.kind.to_s == "DiscardTarget"
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            value_span,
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
            node.integer_literal,
            node.block_parameters,
            node.header_span,
            node.multi_assignment_layout,
            node.external_parameter_name,
            node.float_literal
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should_not be_empty
  end

  it "rejects an underscore forged as a readable local variable" do
    result = discard_assignment_complete!("_ = 1\n", "forged-var-underscore")
    tree = result.tree.not_nil!
    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "forged-var-underscore") do |node|
        if node.kind.to_s == "DiscardTarget"
          AdamasV2::SyntaxNode.new(node.ref, AdamasV2::SyntaxNodeKind::Var, node.span, "_", nil, node.children)
        else
          node
        end
      end
    end
    error.message.not_nil!.should_not be_empty
  end

  it "rejects a discard moved from the assignment target slot" do
    result = discard_assignment_complete!("_ = 1\n", "forged-discard-slot")
    tree = result.tree.not_nil!
    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "forged-discard-slot") do |node|
        if node.kind.assign?
          AdamasV2::SyntaxNode.new(
            node.ref,
            node.kind,
            node.span,
            node.name,
            node.value,
            node.children.reverse,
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
            node.external_parameter_name,
            node.float_literal
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should_not be_empty
  end

  it "rejects a discard detached from every assignment owner" do
    result = discard_assignment_complete!("_ = 1\n", "forged-discard-root")
    tree = result.tree.not_nil!
    target = tree.nodes.find { |node| node.kind.to_s == "DiscardTarget" }.not_nil!
    error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, target.ref, "forged-discard-root") { |node| node }
    end
    error.message.not_nil!.should_not be_empty
  end

  it "requires a discard leaf to cover one standalone source code token" do
    source = "_ = 7\n"
    result = discard_assignment_complete!(source, "forged-discard-embedded-token")
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.assign?).not_nil!
    target = tree.resolve(assignment.children.first)
    forged_source = "@_ =7\n"
    forged_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("discard-assignment", "mem://discard-assignment/forged-embedded-token", "root"),
      forged_source.to_slice
    )
    arena = AdamasV2::ArenaId.create(forged_revision, "discard-at-embedded-token")
    rebound_refs = Hash(Int64, AdamasV2::NodeRef).new
    tree.nodes.each do |node|
      rebound_refs[node.ref.index] = AdamasV2::NodeRef.new(arena, node.ref.index)
    end
    forged_nodes = tree.nodes.map do |node|
      span = if node.ref == target.ref
               AdamasV2::SourceSpan.new(forged_revision, 1_i64, 2_i64)
             elsif node.ref == assignment.ref
               AdamasV2::SourceSpan.new(forged_revision, 1_i64, node.span.end_byte)
             else
               AdamasV2::SourceSpan.new(forged_revision, node.span.start_byte, node.span.end_byte)
             end
      name_span = node.name_span.try { |value| AdamasV2::SourceSpan.new(forged_revision, value.start_byte, value.end_byte) }
      end_span = node.end_span.try { |value| AdamasV2::SourceSpan.new(forged_revision, value.start_byte, value.end_byte) }
      header_span = node.header_span.try { |value| AdamasV2::SourceSpan.new(forged_revision, value.start_byte, value.end_byte) }
      children = node.children.map { |ref| rebound_refs[ref.index] }
      AdamasV2::SyntaxNode.new(
        rebound_refs[node.ref.index],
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
        end_span,
        node.integer_literal,
        node.block_parameters,
        header_span,
        node.multi_assignment_layout,
        external_parameter_name: node.external_parameter_name,
        float_literal: node.float_literal
      )
    end

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(
        forged_revision,
        arena,
        rebound_refs[tree.root.index],
        forged_nodes
      )
    end
    error.message.not_nil!.includes?("DiscardTarget").should be_true
  end
end
