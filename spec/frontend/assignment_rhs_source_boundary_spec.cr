require "../spec_helper"
require "set"

private ASSIGN_EXPRESSIONS_CASE_SOURCE = <<-CRYSTAL
  class AssignExpressionsSourceBoundary
    def run(flag : Bool)
      item = case flag
      when true
        1
      else
        2
      end
      flag
    end
  end
  CRYSTAL

private ASSIGN_EXPRESSIONS_SCALAR_SOURCE = <<-CRYSTAL
  class AssignExpressionsSourceBoundary
    def run(flag : Bool)
      item = 1
      flag
    end
  end
  CRYSTAL

private ASSIGN_EXPRESSIONS_GROUPED_SOURCE = <<-CRYSTAL
  class AssignExpressionsSourceBoundary
    def run(flag : Bool)
      item = (case flag
      when true
        1
      else
        2
      end)
      flag
    end
  end
  CRYSTAL

private ASSIGN_EXPRESSIONS_REJECTION = "Assign value must be one expression, not a statement list"

private def assign_expressions_boundary_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("assign-expressions-boundary-#{label}", "mem://assign-expressions-boundary/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def assign_expressions_boundary_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def assign_expressions_boundary_assignment(
  tree : AdamasV2::SyntaxTree,
  value_kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    next false unless node.kind.assign? && node.children.size == 2

    target = tree.resolve(node.children.first)
    value = tree.resolve(node.children.last)
    target.kind.var? && target.name == "item" && value.kind == value_kind
  end.not_nil!
end

private def assign_expressions_boundary_trailing_var(
  tree : AdamasV2::SyntaxTree,
  source : String,
) : AdamasV2::SyntaxNode
  trailing_start = source.rindex("flag").not_nil!.to_i64
  tree.nodes.find do |node|
    node.kind.var? && node.name == "flag" && node.span.start_byte == trailing_start &&
      node.span.end_byte == trailing_start + "flag".bytesize
  end.not_nil!
end

private def assign_expressions_boundary_postorder(
  ref : AdamasV2::NodeRef,
  source_arena : AdamasV2::ArenaId,
  source_nodes : Array(AdamasV2::SyntaxNode),
  replacements : Hash(Int64, AdamasV2::SyntaxNode),
  visiting : Set(Int64),
  visited : Set(Int64),
  ordered : Array(AdamasV2::NodeRef),
) : Nil
  raise "intermediate graph contains a foreign ref" unless ref.owner == source_arena
  raise "intermediate graph contains an invalid index" unless ref.index >= 0 && ref.index < source_nodes.size.to_i64
  return if visited.includes?(ref.index)
  raise "intermediate graph contains a cycle" if visiting.includes?(ref.index)

  visiting.add(ref.index)
  node = replacements.has_key?(ref.index) ? replacements[ref.index] : source_nodes[ref.index.to_i32]
  raise "intermediate graph node/ref mismatch" unless node.ref == ref
  node.children.each do |child|
    assign_expressions_boundary_postorder(child, source_arena, source_nodes, replacements, visiting, visited, ordered)
  end
  visiting.delete(ref.index)
  visited.add(ref.index)
  ordered << ref
end

private def assign_expressions_boundary_rebase(
  tree : AdamasV2::SyntaxTree,
  label : String,
  replacements : Hash(Int64, AdamasV2::SyntaxNode),
  added_nodes : Array(AdamasV2::SyntaxNode),
) : Tuple(AdamasV2::SourceRevision, AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode))
  source_nodes = tree.nodes.dup
  source_nodes.concat(added_nodes)
  ordered = [] of AdamasV2::NodeRef
  assign_expressions_boundary_postorder(
    tree.root,
    tree.arena_id,
    source_nodes,
    replacements,
    Set(Int64).new,
    Set(Int64).new,
    ordered
  )
  raise "rebased graph did not place root last" unless !ordered.empty? && ordered[ordered.size - 1] == tree.root

  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("assign-expressions-boundary-rebased-#{label}", "mem://assign-expressions-boundary/rebased/#{label}", "root"),
    tree.revision.bytes
  )
  arena = AdamasV2::ArenaId.create(revision, "assign-expressions-boundary-rebased-#{label}")
  remapped = Hash(Int64, AdamasV2::NodeRef).new
  ordered.each_with_index do |old_ref, index|
    remapped[old_ref.index] = AdamasV2::NodeRef.new(arena, index.to_i64)
  end

  span_for = ->(span : AdamasV2::SourceSpan) {
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  }
  nodes = ordered.map do |old_ref|
    original = replacements.has_key?(old_ref.index) ? replacements[old_ref.index] : source_nodes[old_ref.index.to_i32]
    children = original.children.map do |child|
      remapped[child.index] || raise "rebasing lost child ref #{child.index}"
    end
    parameters = original.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, span_for.call(parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      remapped[old_ref.index],
      original.kind,
      span_for.call(original.span),
      original.name,
      original.value,
      children,
      original.call_form,
      original.name_span.try { |span| span_for.call(span) },
      original.path_is_absolute,
      original.is_struct,
      original.is_abstract,
      original.visibility,
      original.end_span.try { |span| span_for.call(span) },
      original.integer_literal,
      parameters,
      original.header_span.try { |span| span_for.call(span) }
    )
  end
  root = remapped[tree.root.index] || raise "rebasing lost root"
  {revision, arena, root, nodes}
end

private def assign_expressions_boundary_unchanged_rebase(
  tree : AdamasV2::SyntaxTree,
  label : String,
) : AdamasV2::SyntaxTree
  revision, arena, root, nodes = assign_expressions_boundary_rebase(
    tree,
    label,
    Hash(Int64, AdamasV2::SyntaxNode).new,
    [] of AdamasV2::SyntaxNode
  )
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def assign_expressions_boundary_forgery(
  tree : AdamasV2::SyntaxTree,
  source : String,
  value_kind : AdamasV2::SyntaxNodeKind,
  label : String,
) : Tuple(AdamasV2::SourceRevision, AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode))
  assignment = assign_expressions_boundary_assignment(tree, value_kind)
  target = tree.resolve(assignment.children.first)
  value = tree.resolve(assignment.children.last)
  trailing = assign_expressions_boundary_trailing_var(tree, source)
  outer_body = tree.nodes.find do |node|
    node.kind.expressions? && node.children == [assignment.ref, trailing.ref]
  end.not_nil!
  method_body = tree.nodes.find do |node|
    node.kind.method_body? && node.children == [outer_body.ref]
  end.not_nil!

  source_nodes = tree.nodes.dup
  expressions_ref = AdamasV2::NodeRef.new(tree.arena_id, source_nodes.size.to_i64)
  expressions = AdamasV2::SyntaxNode.new(
    expressions_ref,
    AdamasV2::SyntaxNodeKind::Expressions,
    AdamasV2::SourceSpan.new(tree.revision, value.span.start_byte, trailing.span.end_byte),
    nil,
    nil,
    [value.ref, trailing.ref]
  )
  source_nodes << expressions

  assignment_with_statement_list_rhs = AdamasV2::SyntaxNode.new(
    assignment.ref,
    assignment.kind,
    AdamasV2::SourceSpan.new(tree.revision, target.span.start_byte, trailing.span.end_byte),
    assignment.name,
    assignment.value,
    [target.ref, expressions_ref],
    assignment.call_form,
    assignment.name_span,
    assignment.path_is_absolute,
    assignment.is_struct,
    assignment.is_abstract,
    assignment.visibility,
    assignment.end_span,
    assignment.integer_literal,
    assignment.block_parameters,
    assignment.header_span
  )
  method_body_with_direct_assignment = AdamasV2::SyntaxNode.new(
    method_body.ref,
    method_body.kind,
    method_body.span,
    method_body.name,
    method_body.value,
    [assignment.ref],
    method_body.call_form,
    method_body.name_span,
    method_body.path_is_absolute,
    method_body.is_struct,
    method_body.is_abstract,
    method_body.visibility,
    method_body.end_span,
    method_body.integer_literal,
    method_body.block_parameters,
    method_body.header_span
  )
  replacements = Hash(Int64, AdamasV2::SyntaxNode).new
  replacements[assignment.ref.index] = assignment_with_statement_list_rhs
  replacements[method_body.ref.index] = method_body_with_direct_assignment
  assign_expressions_boundary_rebase(tree, label, replacements, [expressions])
end

describe "assignment RHS source-boundary adversary" do
  it "revalidates an unchanged parsed graph after pruning and fresh-revision rebasing" do
    parsed = assign_expressions_boundary_parse(ASSIGN_EXPRESSIONS_CASE_SOURCE, "case-control")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    original = parsed.tree.not_nil!
    original_assignment = assign_expressions_boundary_assignment(original, AdamasV2::SyntaxNodeKind::Case)
    original_value = original.resolve(original_assignment.children.last)
    original_value.kind.should eq(AdamasV2::SyntaxNodeKind::Case)

    revision, arena, root, nodes = assign_expressions_boundary_rebase(
      original,
      "case-unchanged-control",
      Hash(Int64, AdamasV2::SyntaxNode).new,
      [] of AdamasV2::SyntaxNode
    )
    revision.id.should_not eq(original.revision.id)
    arena.should_not eq(original.arena_id)
    root.index.should eq(nodes.size.to_i64 - 1)
    control = AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
    rebased_assignment = assign_expressions_boundary_assignment(control, AdamasV2::SyntaxNodeKind::Case)
    control.resolve(rebased_assignment.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Case)
  end

  it "requires the specific assignment-RHS guard for an authentic Case plus trailing statement forgery" do
    parsed = assign_expressions_boundary_parse(ASSIGN_EXPRESSIONS_CASE_SOURCE, "case-forgery")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    original = parsed.tree.not_nil!
    assignment = assign_expressions_boundary_assignment(original, AdamasV2::SyntaxNodeKind::Case)
    original.resolve(assignment.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    trailing = assign_expressions_boundary_trailing_var(original, ASSIGN_EXPRESSIONS_CASE_SOURCE)
    assign_expressions_boundary_text(parsed.revision, trailing.span).should eq("flag")

    revision, arena, root, nodes = assign_expressions_boundary_forgery(
      original,
      ASSIGN_EXPRESSIONS_CASE_SOURCE,
      AdamasV2::SyntaxNodeKind::Case,
      "case-statement-list-rhs"
    )
    root.index.should eq(nodes.size.to_i64 - 1)
    error = expect_raises(ArgumentError, ASSIGN_EXPRESSIONS_REJECTION) do
      AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
    end
    error.message.should eq(ASSIGN_EXPRESSIONS_REJECTION)
  end

  it "rejects the analogous scalar-RHS statement-list forgery at the same boundary" do
    parsed = assign_expressions_boundary_parse(ASSIGN_EXPRESSIONS_SCALAR_SOURCE, "scalar-observation")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    original = parsed.tree.not_nil!
    revision, arena, root, nodes = assign_expressions_boundary_forgery(
      original,
      ASSIGN_EXPRESSIONS_SCALAR_SOURCE,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      "scalar-statement-list-observation"
    )
    error = expect_raises(ArgumentError, ASSIGN_EXPRESSIONS_REJECTION) do
      AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
    end
    error.message.should eq(ASSIGN_EXPRESSIONS_REJECTION)
  end

  it "preserves explicit grouping as a positive single-expression assignment value" do
    parsed = assign_expressions_boundary_parse(ASSIGN_EXPRESSIONS_GROUPED_SOURCE, "grouped-positive")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    original = parsed.tree.not_nil!
    assignment = assign_expressions_boundary_assignment(original, AdamasV2::SyntaxNodeKind::ExpressionsParen)
    value = original.resolve(assignment.children.last)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    value.children.size.should eq(1)
    original.resolve(value.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    assign_expressions_boundary_text(parsed.revision, value.span).should start_with("(case flag")
    assign_expressions_boundary_text(parsed.revision, value.span).should end_with("end)")

    grouped = assign_expressions_boundary_unchanged_rebase(original, "grouped-positive-control")
    grouped_assignment = assign_expressions_boundary_assignment(grouped, AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped_value = grouped.resolve(grouped_assignment.children.last)
    grouped_value.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    grouped.resolve(grouped_value.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Case)
  end
end
