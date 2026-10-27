require "../spec_helper"

private def case_pattern_ownership_tree(source : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-pattern-ownership", "mem://case-pattern/ownership", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
  tree
end

private def case_pattern_ownership_copy_node(
  node : AdamasV2::SyntaxNode,
  ref : AdamasV2::NodeRef = node.ref,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  span : AdamasV2::SourceSpan = node.span,
  name : String? = node.name,
  value : String? = node.value,
  children : Array(AdamasV2::NodeRef) = node.children,
  name_span : AdamasV2::SourceSpan? = node.name_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    ref, kind, span, name, value, children, node.call_form, name_span,
    node.path_is_absolute, node.is_struct, node.is_abstract, node.visibility,
    node.end_span, node.integer_literal, node.block_parameters, node.header_span,
    node.multi_assignment_layout, node.external_parameter_name, node.float_literal
  )
end

private def case_pattern_ownership_pattern(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  patterns = tree.nodes.select { |node| node.kind.to_s == "TuplePattern" }
  patterns.size.should eq(1)
  patterns.first
end

private def case_pattern_ownership_wildcard(
  tree : AdamasV2::SyntaxTree,
  pattern : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxNode
  wildcards = pattern.children.map { |ref| tree.resolve(ref) }.select { |node| node.kind.to_s == "WildcardPattern" }
  wildcards.size.should eq(1)
  wildcards.first
end

private def case_pattern_ownership_rejects(
  tree : AdamasV2::SyntaxTree,
  nodes : Array(AdamasV2::SyntaxNode),
  label : String,
) : Nil
  error = expect_raises(ArgumentError) do
    AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
  end
  error.message.not_nil!.should_not be_empty, label
end

private def case_pattern_ownership_pruned_wildcard_graph(
  tree : AdamasV2::SyntaxTree,
  pattern : AdamasV2::SyntaxNode,
  wildcard : AdamasV2::SyntaxNode,
) : Tuple(AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode))
  source_nodes = tree.nodes
  wildcard.child_count.should eq(0)
  pattern_index = pattern.ref.index.to_i32
  source_nodes[pattern_index] = case_pattern_ownership_copy_node(
    pattern,
    children: pattern.children.reject { |child| child == wildcard.ref }
  )

  old_to_new = Array(Int32).new(source_nodes.size, -1)
  next_index = 0
  source_nodes.each_with_index do |node, old_index|
    next if node.ref == wildcard.ref
    old_to_new[old_index] = next_index
    next_index += 1
  end

  compacted = [] of AdamasV2::SyntaxNode
  source_nodes.each_with_index do |node, old_index|
    next if node.ref == wildcard.ref
    new_index = old_to_new[old_index]
    new_ref = AdamasV2::NodeRef.new(tree.arena_id, new_index.to_i64)
    child_refs = node.children.map do |child|
      mapped = old_to_new[child.index.to_i32]
      mapped.should be >= 0, "the omitted wildcard must be detached from every retained node"
      AdamasV2::NodeRef.new(tree.arena_id, mapped.to_i64)
    end
    compacted << case_pattern_ownership_copy_node(node, ref: new_ref, children: child_refs)
  end

  root_index = old_to_new[tree.root.index.to_i32]
  root_index.should be >= 0
  {AdamasV2::NodeRef.new(tree.arena_id, root_index.to_i64), compacted}
end

private def case_pattern_ownership_rebase(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  label : String,
) : Tuple(AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode))
  arena = AdamasV2::ArenaId.create(revision, "case-pattern-ownership-#{label}")
  ref_for = ->(ref : AdamasV2::NodeRef) {
    AdamasV2::NodeRef.new(arena, ref.index)
  }
  span_for = ->(span : AdamasV2::SourceSpan) {
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  }
  nodes = tree.nodes.map do |node|
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, span_for.call(parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      ref_for.call(node.ref),
      node.kind,
      span_for.call(node.span),
      node.name,
      node.value,
      node.children.map { |child| ref_for.call(child) },
      node.call_form,
      node.name_span.try { |span| span_for.call(span) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| span_for.call(span) },
      node.integer_literal,
      parameters,
      node.header_span.try { |span| span_for.call(span) },
      node.multi_assignment_layout,
      node.external_parameter_name,
      node.float_literal
    )
  end
  {arena, ref_for.call(tree.root), nodes}
end

describe "Case tuple-pattern source ownership" do
  it "accepts the unchanged public tree before adversarial mutations" do
    source = "case {left, right}\nwhen {Entry::A, _}\n  1\nend\n"
    tree = case_pattern_ownership_tree(source)
    pattern = case_pattern_ownership_pattern(tree)
    pattern.kind.should eq(AdamasV2::SyntaxNodeKind::TuplePattern)
    pattern.children.size.should eq(2)
    case_pattern_ownership_wildcard(tree, pattern).kind.should eq(AdamasV2::SyntaxNodeKind::WildcardPattern)
  end

  it "rejects reordered or source-omitting pattern children in otherwise reachable arenas" do
    source = "case {left, right}\nwhen {Entry::A, _}\n  1\nend\n"
    tree = case_pattern_ownership_tree(source)
    pattern = case_pattern_ownership_pattern(tree)
    wildcard = case_pattern_ownership_wildcard(tree, pattern)

    reordered = tree.nodes
    reordered[pattern.ref.index.to_i32] = case_pattern_ownership_copy_node(
      pattern,
      children: pattern.children.reverse
    )
    case_pattern_ownership_rejects(tree, reordered, "reordered tuple-pattern children")

    root, pruned = case_pattern_ownership_pruned_wildcard_graph(tree, pattern, wildcard)
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, root, pruned)
    end
    error.message.not_nil!.should_not be_empty
  end

  it "keeps tuple patterns and wildcard leaves out of ordinary tuple-value and subject roles" do
    source = "case {left, right}\nwhen {Entry::A, _}\n  1\nend\n"
    tree = case_pattern_ownership_tree(source)
    pattern = case_pattern_ownership_pattern(tree)

    ordinary_value = tree.nodes
    ordinary_value[pattern.ref.index.to_i32] = case_pattern_ownership_copy_node(
      pattern,
      kind: AdamasV2::SyntaxNodeKind::TupleLiteral
    )
    wildcard = case_pattern_ownership_wildcard(tree, pattern)
    ordinary_value[wildcard.ref.index.to_i32] = case_pattern_ownership_copy_node(
      wildcard,
      kind: AdamasV2::SyntaxNodeKind::Var,
      name: "_",
      name_span: wildcard.span
    )
    case_pattern_ownership_rejects(tree, ordinary_value, "TuplePattern cannot become an ordinary tuple value")

    subject = tree.nodes.find { |node| node.kind.tuple_literal? }.not_nil!
    subject_pattern = tree.nodes
    subject_pattern[subject.ref.index.to_i32] = case_pattern_ownership_copy_node(
      subject,
      kind: AdamasV2::SyntaxNodeKind::TuplePattern
    )
    case_pattern_ownership_rejects(tree, subject_pattern, "TuplePattern cannot own the Case subject slot")
  end

  it "rejects wildcard payload metadata and a same-width non-underscore token span" do
    source = "case {left, right}\nwhen {Entry::A, _}\n  1\nend\n"
    tree = case_pattern_ownership_tree(source)
    pattern = case_pattern_ownership_pattern(tree)
    wildcard = case_pattern_ownership_wildcard(tree, pattern)

    metadata = tree.nodes
    metadata[wildcard.ref.index.to_i32] = case_pattern_ownership_copy_node(
      wildcard,
      name: "_",
      name_span: wildcard.span
    )
    case_pattern_ownership_rejects(tree, metadata, "WildcardPattern must not carry identifier metadata")

    comma_start = source.byte_index(", _").not_nil!.to_i64
    comma_span = AdamasV2::SourceSpan.new(tree.revision, comma_start, comma_start + 1)
    wrong_token = tree.nodes
    wrong_token[wildcard.ref.index.to_i32] = case_pattern_ownership_copy_node(wildcard, span: comma_span)
    case_pattern_ownership_rejects(tree, wrong_token, "WildcardPattern must own the exact underscore byte")
  end

  it "rejects a same-width newline substituted into the tuple-pattern closing gap" do
    source = "case {left, right}\nwhen {Entry::A, _ }\n  1\nend\n"
    tree = case_pattern_ownership_tree(source)
    pattern = case_pattern_ownership_pattern(tree)
    pattern.span.start_byte.should eq(source.byte_index("{Entry::A").not_nil!.to_i64)

    original_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("case-pattern-ownership-original", "mem://case-pattern/ownership/original", "root"),
      source.to_slice
    )
    original_arena, original_root, original_nodes = case_pattern_ownership_rebase(tree, original_revision, "original")
    original_tree = AdamasV2::SyntaxTree.new(original_revision, original_arena, original_root, original_nodes)
    original_tree.resolve(original_tree.root).kind.should eq(tree.resolve(tree.root).kind)

    gap_offset = source.byte_index("_ }").not_nil! + 1
    changed_bytes = source.to_slice.dup
    changed_bytes[gap_offset] = '\n'.ord.to_u8
    changed_source = String.new(changed_bytes)
    changed_source.bytesize.should eq(source.bytesize)

    changed_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("case-pattern-ownership-newline", "mem://case-pattern/ownership/newline", "root"),
      changed_source.to_slice
    )
    parsed = AdamasV2::Parser.new(changed_revision).parse
    parsed.status.should_not eq(AdamasV2::ParseStatus::Complete)
    parsed.tree.should be_nil

    arena, root, rebased_nodes = case_pattern_ownership_rebase(tree, changed_revision, "newline")
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(changed_revision, arena, root, rebased_nodes)
    end
  end

  it "keeps ordinary tuple conditions on the stricter case-header separators" do
    source = "case {left, right}\nwhen {Entry::A, Entry::B }\n  1\nend\n"
    tree = case_pattern_ownership_tree(source)
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    subject = tree.resolve(case_node.children.first)
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)
    arm = tree.resolve(case_node.children[1])
    header = tree.resolve(arm.children.first)
    condition = tree.resolve(header.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::TupleLiteral)

    original_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("case-tuple-condition-original", "mem://case-pattern/tuple-condition/original", "root"),
      source.to_slice
    )
    original_arena, original_root, original_nodes = case_pattern_ownership_rebase(tree, original_revision, "tuple-condition-original")
    AdamasV2::SyntaxTree.new(original_revision, original_arena, original_root, original_nodes)
      .resolve(original_root).kind.should eq(tree.resolve(tree.root).kind)

    gap_offset = source.byte_index("Entry::B }").not_nil! + "Entry::B".bytesize
    source[gap_offset].should eq(' ')
    changed_bytes = source.to_slice.dup
    changed_bytes[gap_offset] = '\n'.ord.to_u8
    changed_source = String.new(changed_bytes)
    changed_source.bytesize.should eq(source.bytesize)

    changed_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("case-tuple-condition-newline", "mem://case-pattern/tuple-condition/newline", "root"),
      changed_source.to_slice
    )
    parsed = AdamasV2::Parser.new(changed_revision).parse
    parsed.status.should_not eq(AdamasV2::ParseStatus::Complete)
    parsed.tree.should be_nil

    arena, root, rebased_nodes = case_pattern_ownership_rebase(tree, changed_revision, "tuple-condition-newline")
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(changed_revision, arena, root, rebased_nodes)
    end
  end
end
