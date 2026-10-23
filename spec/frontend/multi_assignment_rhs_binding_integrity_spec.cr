require "../spec_helper"

private def multi_assignment_rhs_binding_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multi-assignment-rhs-binding", "mem://multi-assignment/rhs-binding/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def multi_assignment_rhs_binding_text(
  revision : AdamasV2::SourceRevision,
  node : AdamasV2::SyntaxNode,
) : String
  node.span.validate_for!(revision)
  String.new(revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def multi_assignment_rhs_binding_forge(
  result : AdamasV2::ParseResult,
  victim : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxTree
  tree = result.tree.not_nil!
  arena = AdamasV2::ArenaId.create(result.revision, "multi-assignment-rhs-binding-forgery")
  refs = tree.nodes.map_with_index { |_, index| AdamasV2::NodeRef.new(arena, index.to_i64) }
  nodes = tree.nodes.map_with_index do |node, index|
    children = node.children.map { |child| refs[child.index.to_i32] }
    if node.ref == victim.ref
      call_form = kind.call? ? AdamasV2::CallForm::Implicit : nil
      name_span = kind.call? ? node.span : nil
      AdamasV2::SyntaxNode.new(
        refs[index], kind, node.span, node.name, nil, [] of AdamasV2::NodeRef,
        call_form, name_span
      )
    else
      layout = node.multi_assignment_layout.try do |candidate|
        AdamasV2::MultiAssignmentLayout.new(candidate.target_count, candidate.assignment_span)
      end
      AdamasV2::SyntaxNode.new(
        refs[index], node.kind, node.span, node.name, node.value, children,
        node.call_form, node.name_span, node.path_is_absolute, node.is_struct,
        node.is_abstract, node.visibility, node.end_span, node.integer_literal,
        node.block_parameters, node.header_span, layout
      )
    end
  end

  nodes.each_with_index do |node, index|
    node.span.should eq(tree.nodes[index].span)
  end
  AdamasV2::SyntaxTree.new(result.revision, arena, refs[tree.root.index.to_i32], nodes)
end

private def multi_assignment_rhs_binding_assert_replay_rejects(
  source : String,
  label : String,
  assignment_source : String,
  rhs_child_index : Int32,
  replacement : AdamasV2::SyntaxNodeKind,
) : Nil
  result = multi_assignment_rhs_binding_parse(source, label)
  issue = result.issue.try { |value| "#{value.code}: #{value.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
  result.issue.should be_nil
  result.tree.should_not be_nil

  tree = result.tree.not_nil!
  matches = tree.nodes.select(&.kind.multi_assign?).select do |node|
    multi_assignment_rhs_binding_text(result.revision, node) == assignment_source
  end
  matches.size.should eq(1)
  assignment = matches.first
  layout = assignment.multi_assignment_layout.not_nil!
  rhs_child_index.should be >= layout.target_count
  victim = tree.resolve(assignment.children[rhs_child_index])
  victim.span.validate_for!(result.revision)

  error = expect_raises(ArgumentError) do
    multi_assignment_rhs_binding_forge(result, victim, replacement)
  end
  (error.message || "").should start_with("Multi-assignment binding:")
end

private def multi_assignment_rhs_binding_assert_replay_rejects_leaf(
  source : String,
  label : String,
  victim_kind : AdamasV2::SyntaxNodeKind,
  victim_start_byte : Int64,
  replacement : AdamasV2::SyntaxNodeKind,
) : Nil
  result = multi_assignment_rhs_binding_parse(source, label)
  issue = result.issue.try { |value| "#{value.code}: #{value.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
  result.issue.should be_nil
  result.tree.should_not be_nil

  tree = result.tree.not_nil!
  assignments = tree.nodes.select(&.kind.multi_assign?)
  assignments.size.should eq(1)
  assignment = assignments.first
  layout = assignment.multi_assignment_layout.not_nil!
  first_rhs = tree.resolve(assignment.children[layout.target_count])
  victims = tree.nodes.select do |node|
    node.kind == victim_kind && node.name == "right" && node.span.start_byte == victim_start_byte &&
      first_rhs.span.start_byte <= node.span.start_byte && node.span.end_byte <= first_rhs.span.end_byte
  end
  victims.size.should eq(1)
  victim = victims.first
  multi_assignment_rhs_binding_text(result.revision, victim).should eq("right")

  error = expect_raises(ArgumentError) do
    multi_assignment_rhs_binding_forge(result, victim, replacement)
  end
  (error.message || "").should start_with("Multi-assignment binding:")
end

describe "multi-assignment RHS binding integrity" do
  it "replays root and receiver-free method RHS Var/implicit-Call choices" do
    cases = [
      {
        label:       "root-call-as-var",
        source:      "first, @slot = first, first\n",
        assignment:  "first, @slot = first, first",
        rhs_child:   2,
        replacement: AdamasV2::SyntaxNodeKind::Var,
      },
      {
        label:       "root-var-as-call",
        source:      "@slot, last = first, last\n",
        assignment:  "@slot, last = first, last",
        rhs_child:   3,
        replacement: AdamasV2::SyntaxNodeKind::Call,
      },
      {
        label:       "method-call-as-var",
        source:      "class Replay\n  def run\n    first, @slot = first, first\n  end\nend\n",
        assignment:  "first, @slot = first, first",
        rhs_child:   2,
        replacement: AdamasV2::SyntaxNodeKind::Var,
      },
      {
        label:       "method-var-as-call",
        source:      "class Replay\n  def run\n    @slot, last = first, last\n  end\nend\n",
        assignment:  "@slot, last = first, last",
        rhs_child:   3,
        replacement: AdamasV2::SyntaxNodeKind::Call,
      },
    ]

    cases.each do |test_case|
      multi_assignment_rhs_binding_assert_replay_rejects(
        test_case[:source],
        test_case[:label],
        test_case[:assignment],
        test_case[:rhs_child],
        test_case[:replacement]
      )
    end
  end

  it "replays postfix RHS body before condition for authenticated local reads" do
    root_call_body = "left, @slot = (right if right = 1), 2\n"
    multi_assignment_rhs_binding_assert_replay_rejects_leaf(
      root_call_body,
      "root-postfix-unbound-body-call-forged-as-var",
      AdamasV2::SyntaxNodeKind::Call,
      (root_call_body.index("(right if").not_nil! + 1).to_i64,
      AdamasV2::SyntaxNodeKind::Var
    )

    method_var_condition = <<-CRYSTAL
      class Replay
        def run
          left, @slot = ((right = 1) if right), 2
        end
      end
    CRYSTAL
    multi_assignment_rhs_binding_assert_replay_rejects_leaf(
      method_var_condition,
      "method-postfix-bound-condition-var-forged-as-call",
      AdamasV2::SyntaxNodeKind::Var,
      (method_var_condition.index(" if right").not_nil! + 4).to_i64,
      AdamasV2::SyntaxNodeKind::Call
    )
  end

  it "keeps predicate, bang, explicit, and command calls distinct from bare locals" do
    source = <<-CRYSTAL
      root_local, @root_slot = root_local, root_local
      root_predicate, @root_bang = ready?, work!
      root_explicit, @root_command = receiver.explicit(1), consume 1
      class Replay
        def run(argument : Int32)
          local, @slot = argument, argument
          method_predicate, @method_bang = ready?, work!
          method_explicit, @method_command = receiver.explicit(1), consume 1
          if true
            branch_local, @branch_slot = branch_local, branch_local
            consume branch_local
          end
        end
      end
    CRYSTAL
    result = multi_assignment_rhs_binding_parse(source, "valid-call-forms-and-control-scope")
    issue = result.issue.try { |value| "#{value.code}: #{value.message}" }
    result.status.should eq(AdamasV2::ParseStatus::Complete), issue
    result.issue.should be_nil

    tree = result.tree.not_nil!
    ["ready?", "work!"].each do |name|
      calls = tree.nodes.select { |node| node.kind.call? && node.name == name }
      calls.size.should eq(2)
      calls.each do |call|
        call.call_form.should eq(AdamasV2::CallForm::Implicit)
      end
    end

    explicit_calls = tree.nodes.select { |node| node.kind.call? && node.name == "explicit" }
    explicit_calls.size.should eq(2)
    explicit_calls.each do |call|
      call.call_form.should_not eq(AdamasV2::CallForm::Implicit)
    end

    [
      "root_predicate, @root_bang = ready?, work!",
      "method_predicate, @method_bang = ready?, work!",
    ].each do |assignment_source|
      assignment = tree.nodes.find do |node|
        node.kind.multi_assign? && multi_assignment_rhs_binding_text(result.revision, node) == assignment_source
      end.not_nil!
      layout = assignment.multi_assignment_layout.not_nil!
      rhs = assignment.children[layout.target_count..].map { |ref| tree.resolve(ref) }
      rhs.map(&.name).should eq(["ready?", "work!"])
      rhs.each do |call|
        call.kind.call?.should be_true
        call.call_form.should eq(AdamasV2::CallForm::Implicit)
      end
    end

    [
      "root_explicit, @root_command = receiver.explicit(1), consume 1",
      "method_explicit, @method_command = receiver.explicit(1), consume 1",
    ].each do |assignment_source|
      assignment = tree.nodes.find do |node|
        node.kind.multi_assign? && multi_assignment_rhs_binding_text(result.revision, node) == assignment_source
      end.not_nil!
      layout = assignment.multi_assignment_layout.not_nil!
      rhs = assignment.children[layout.target_count..].map { |ref| tree.resolve(ref) }
      rhs.map(&.name).should eq(["explicit", "consume"])
      rhs[0].call_form.should_not eq(AdamasV2::CallForm::Implicit)
      rhs[1].children.size.should eq(1)
      tree.resolve(rhs[1].children.first).kind.number_literal?.should be_true
    end

    command_calls = tree.nodes.select { |node| node.kind.call? && node.name == "consume" }
    command_calls.size.should eq(3)
    command_calls.each do |call|
      call.children.size.should eq(1)
    end
    command_calls.count { |call| tree.resolve(call.children.first).kind.number_literal? }.should eq(2)
    command_calls.count { |call| tree.resolve(call.children.first).kind.var? }.should eq(1)

    branch_assignment = tree.nodes.find do |node|
      node.kind.multi_assign? && multi_assignment_rhs_binding_text(result.revision, node) ==
        "branch_local, @branch_slot = branch_local, branch_local"
    end.not_nil!
    branch_layout = branch_assignment.multi_assignment_layout.not_nil!
    branch_assignment.children[branch_layout.target_count..].map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SyntaxNodeKind::Call,
    ])
  end

  it "restores local scope after traversing a call-block RHS" do
    source = <<-CRYSTAL
      class Replay
        def run(receiver)
          captured, @slot = receiver.map { |item| item }, item
        end
      end
    CRYSTAL
    result = multi_assignment_rhs_binding_parse(source, "call-block-rhs-scope-restore")
    issue = result.issue.try { |value| "#{value.code}: #{value.message}" }
    result.status.should eq(AdamasV2::ParseStatus::Complete), issue
    result.issue.should be_nil

    tree = result.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.multi_assign? && multi_assignment_rhs_binding_text(result.revision, node) ==
        "captured, @slot = receiver.map { |item| item }, item"
    end.not_nil!
    layout = assignment.multi_assignment_layout.not_nil!
    rhs = assignment.children[layout.target_count..].map { |ref| tree.resolve(ref) }
    rhs.size.should eq(2)
    rhs[0].kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    block = tree.resolve(rhs[0].children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["item"])
    block_body = tree.resolve(block.children.first)
    block_body.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    block_body.name.should eq("item")

    rhs[1].kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    rhs[1].call_form.should eq(AdamasV2::CallForm::Implicit)
    rhs[1].name.should eq("item")
    rhs[1].children.should be_empty
  end
end
