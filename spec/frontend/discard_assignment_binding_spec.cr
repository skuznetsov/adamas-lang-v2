require "../spec_helper"

private def discard_assignment_binding_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("discard-assignment-binding", "mem://discard-assignment-binding/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def discard_assignment_binding_text(
  result : AdamasV2::ParseResult,
  node : AdamasV2::SyntaxNode,
) : String
  span = node.span
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def discard_assignment_binding_complete!(result : AdamasV2::ParseResult, label : String) : AdamasV2::SyntaxTree
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def discard_assignment_binding_node!(
  result : AdamasV2::ParseResult,
  source_text : String,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  matches = tree.nodes.select do |node|
    discard_assignment_binding_text(result, node) == source_text
  end
  matches.size.should eq(1), source_text
  matches.first
end

private def discard_assignment_binding_assert_no_local_underscore(tree : AdamasV2::SyntaxTree) : Nil
  tree.nodes.any? { |node| node.kind.var? && node.name == "_" }.should be_false
end

private def discard_assignment_binding_assert_leaf!(
  result : AdamasV2::ParseResult,
  tree : AdamasV2::SyntaxTree,
  discard : AdamasV2::SyntaxNode,
) : Nil
  discard.kind.to_s.should eq("DiscardTarget")
  discard.name.should be_nil
  discard.value.should be_nil
  discard.children.should be_empty
  discard_assignment_binding_text(result, discard).should eq("_")
  discard_assignment_binding_assert_no_local_underscore(tree)
end

private def discard_assignment_binding_hash_case_subject(
  source : String,
  label : String,
  target_kind : AdamasV2::SyntaxNodeKind,
  target_name : String?,
  target_end_byte : Int64,
  hash_start_byte : Int64,
) : Bool
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("discard-assignment-binding", "mem://discard-assignment-binding/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  target = arena.append(
    target_kind,
    AdamasV2::SourceSpan.new(revision, 0_i64, target_end_byte),
    name: target_name
  )
  hash = arena.append(
    AdamasV2::SyntaxNodeKind::HashLiteral,
    AdamasV2::SourceSpan.new(revision, hash_start_byte, hash_start_byte + 2)
  )
  assignment = arena.append(
    AdamasV2::SyntaxNodeKind::Assign,
    AdamasV2::SourceSpan.new(revision, 0_i64, revision.byte_size),
    children: [target, hash]
  )
  arena.empty_typed_hash_case_subject?(assignment)
end

describe "discard assignment binding ownership" do
  it "walks a root discard RHS without binding the discard target" do
    source = "seed = 7\n_ = (fresh = seed)\nfresh\n"
    result = discard_assignment_binding_parse(source, "root-scalar")
    tree = discard_assignment_binding_complete!(result, "root-scalar")

    assignment = discard_assignment_binding_node!(result, "_ = (fresh = seed)")
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    discard = tree.resolve(assignment.children.first)
    discard_assignment_binding_assert_leaf!(result, tree, discard)

    fresh_reads = tree.nodes.select do |node|
      node.name == "fresh" && node.kind.var? && node.span.start_byte > assignment.span.end_byte
    end
    fresh_reads.size.should eq(1)
    discard_assignment_binding_text(result, fresh_reads.first).should eq("fresh")
  end

  it "walks a nominal discard RHS and keeps nested local assignment bindings" do
    source = "module Probe\n  seed = 7\n  _ = (fresh = seed)\n  fresh\nend\n"
    result = discard_assignment_binding_parse(source, "nominal-scalar")
    tree = discard_assignment_binding_complete!(result, "nominal-scalar")

    assignment = discard_assignment_binding_node!(result, "_ = (fresh = seed)")
    discard = tree.resolve(assignment.children.first)
    discard_assignment_binding_assert_leaf!(result, tree, discard)

    fresh_reads = tree.nodes.select do |node|
      node.name == "fresh" && node.kind.var? && node.span.start_byte > assignment.span.end_byte
    end
    fresh_reads.size.should eq(1)
  end

  it "walks a Proc body discard RHS without creating a binding" do
    source = "proc_value = ->(seed : Int32) {\n  _ = seed\n  seed\n}\nproc_value"
    result = discard_assignment_binding_parse(source, "proc-scalar")
    tree = discard_assignment_binding_complete!(result, "proc-scalar")

    assignment = discard_assignment_binding_node!(result, "_ = seed")
    discard = tree.resolve(assignment.children.first)
    discard_assignment_binding_assert_leaf!(result, tree, discard)
    rhs = tree.resolve(assignment.children[1])
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    rhs.name.should eq("seed")

    trailing_seed = tree.nodes.select do |node|
      node.kind.var? && node.name == "seed" && node.span.start_byte > assignment.span.end_byte
    end
    trailing_seed.size.should eq(1)
  end

  it "rejects self-initialization hidden in root and nominal discard RHS values" do
    root = discard_assignment_binding_parse("_ = (fresh = fresh)\n", "root-self-init")
    root.status.should eq(AdamasV2::ParseStatus::Rejected)
    root.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    root.tree.should be_nil

    nominal = discard_assignment_binding_parse(
      "module Probe\n  _ = (fresh = fresh)\nend\n",
      "nominal-self-init"
    )
    nominal.status.should eq(AdamasV2::ParseStatus::Rejected)
    nominal.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
    nominal.tree.should be_nil
  end

  it "keeps earlier local bindings visible when a multi-assignment ends in discard" do
    source = "seed = 7\nother = 8\n_, middle, _ = seed, other, 9\nseed\nmiddle\n"
    result = discard_assignment_binding_parse(source, "multi-final-discard")
    tree = discard_assignment_binding_complete!(result, "multi-final-discard")

    assignment = discard_assignment_binding_node!(result, "_, middle, _ = seed, other, 9")
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::MultiAssign)
    layout = assignment.multi_assignment_layout.not_nil!
    layout.target_count.should eq(3)

    targets = assignment.children[0...layout.target_count].map { |ref| tree.resolve(ref) }
    targets.map(&.kind.to_s).should eq(["DiscardTarget", "Var", "DiscardTarget"])
    discard_assignment_binding_assert_leaf!(result, tree, targets.first)
    discard_assignment_binding_assert_leaf!(result, tree, targets.last)

    values = assignment.children[layout.target_count..].map { |ref| tree.resolve(ref) }
    values.size.should eq(3)
    values[0].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    values[0].name.should eq("seed")
    values[1].kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    values[1].name.should eq("other")

    trailing_middle = tree.nodes.select do |node|
      node.name == "middle" && node.kind.var? && node.span.start_byte > assignment.span.end_byte
    end
    trailing_middle.size.should eq(1)
    discard_assignment_binding_assert_no_local_underscore(tree)
  end

  it "preserves the existing empty-scope rule for a final instance-variable target" do
    source = "known = 7\nleft, @field = known, known\nknown\n"
    result = discard_assignment_binding_parse(source, "multi-final-ivar")
    tree = discard_assignment_binding_complete!(result, "multi-final-ivar")

    assignment = discard_assignment_binding_node!(result, "left, @field = known, known")
    layout = assignment.multi_assignment_layout.not_nil!
    values = assignment.children[layout.target_count..].map { |ref| tree.resolve(ref) }
    values.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Call, AdamasV2::SyntaxNodeKind::Var])
    values.first.call_form.should eq(AdamasV2::CallForm::Implicit)
    values.first.children.should be_empty
  end

  it "unwraps only a source-owned local assignment for empty typed hash case subjects" do
    discard_assignment_binding_hash_case_subject(
      "local = {}",
      "case-local-target",
      AdamasV2::SyntaxNodeKind::Var,
      "local",
      5_i64,
      8_i64
    ).should be_true

    discard_assignment_binding_hash_case_subject(
      "_ = {}",
      "case-discard-target",
      AdamasV2::SyntaxNodeKind::DiscardTarget,
      nil,
      1_i64,
      4_i64
    ).should be_false

    discard_assignment_binding_hash_case_subject(
      "_ = {}",
      "case-forged-local-target",
      AdamasV2::SyntaxNodeKind::Var,
      "local",
      1_i64,
      4_i64
    ).should be_false
  end
end
