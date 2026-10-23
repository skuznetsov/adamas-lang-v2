require "../spec_helper"

private def multi_assignment_integrity_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "multi-assignment-integrity",
      "mem://multi-assignment/integrity/#{label}",
      "root"
    ),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def multi_assignment_integrity_clone(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef) = node.children,
  layout : AdamasV2::MultiAssignmentLayout? = node.multi_assignment_layout,
) : AdamasV2::SyntaxNode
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
    layout
  )
end

private def multi_assignment_integrity_span(
  revision : AdamasV2::SourceRevision,
  start_byte : Int64,
  end_byte : Int64,
) : AdamasV2::SourceSpan
  AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
end

private def multi_assignment_integrity_type_name_rhs_tree(
  source : String,
  label : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multi-assignment-integrity", "mem://multi-assignment/integrity/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, label)
  target_a_start = source.index("a, b = Int32").not_nil!.to_i64
  target_b_start = target_a_start + "a, ".bytesize.to_i64
  assignment_start = source.index('=').not_nil!.to_i64
  value_start = source.index("Int32").not_nil!.to_i64
  value_end = value_start + "Int32".bytesize.to_i64
  first_target_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  second_target_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  value_ref = AdamasV2::NodeRef.new(arena, 2_i64)
  root = AdamasV2::NodeRef.new(arena, 3_i64)
  nodes = [
    AdamasV2::SyntaxNode.new(
      first_target_ref,
      AdamasV2::SyntaxNodeKind::Var,
      multi_assignment_integrity_span(revision, target_a_start, target_a_start + 1),
      "a",
      nil,
      [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      second_target_ref,
      AdamasV2::SyntaxNodeKind::Var,
      multi_assignment_integrity_span(revision, target_b_start, target_b_start + 1),
      "b",
      nil,
      [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      value_ref,
      AdamasV2::SyntaxNodeKind::TypeName,
      multi_assignment_integrity_span(revision, value_start, value_end),
      nil,
      "Int32",
      [] of AdamasV2::NodeRef
    ),
    AdamasV2::SyntaxNode.new(
      root,
      AdamasV2::SyntaxNodeKind::MultiAssign,
      multi_assignment_integrity_span(revision, target_a_start, value_end),
      nil,
      nil,
      [first_target_ref, second_target_ref, value_ref],
      multi_assignment_layout: AdamasV2::MultiAssignmentLayout.new(
        2,
        multi_assignment_integrity_span(revision, assignment_start, assignment_start + 1)
      )
    ),
  ]
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def multi_assignment_integrity_nested_forgery(
  source : String,
  label : String,
) : Tuple(AdamasV2::SourceRevision, Array(AdamasV2::SyntaxNode), AdamasV2::NodeRef)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multi-assignment-integrity", "mem://multi-assignment/integrity/#{label}", "root"),
    source.to_slice
  )
  target_start = source.index("a, b = true, false").not_nil!.to_i64
  target_b_start = target_start + "a, ".bytesize.to_i64
  equals_start = source.index('=').not_nil!.to_i64
  true_start = target_start + "a, b = ".bytesize.to_i64
  false_start = source.index("false").not_nil!.to_i64
  builder = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  first_target = builder.append(
    AdamasV2::SyntaxNodeKind::Var,
    multi_assignment_integrity_span(revision, target_start, target_start + 1),
    name: "a"
  )
  second_target = builder.append(
    AdamasV2::SyntaxNodeKind::Var,
    multi_assignment_integrity_span(revision, target_b_start, target_b_start + 1),
    name: "b"
  )
  first_value = builder.append(
    AdamasV2::SyntaxNodeKind::BoolLiteral,
    multi_assignment_integrity_span(revision, true_start, true_start + "true".bytesize.to_i64),
    value: "true"
  )
  second_value = builder.append(
    AdamasV2::SyntaxNodeKind::BoolLiteral,
    multi_assignment_integrity_span(revision, false_start, false_start + "false".bytesize.to_i64),
    value: "false"
  )
  assignment = multi_assignment_integrity_span(revision, equals_start, equals_start + 1)
  multi_assign = builder.append(
    AdamasV2::SyntaxNodeKind::MultiAssign,
    multi_assignment_integrity_span(revision, target_start, false_start + "false".bytesize.to_i64),
    children: [first_target, second_target, first_value, second_value],
    multi_assignment_layout: AdamasV2::MultiAssignmentLayout.new(2, assignment)
  )
  {revision, builder.nodes_snapshot, multi_assign}
end

module AdamasV2
  class MultiAssignmentValidatorProbe
    def self.validate_source!(revision : SourceRevision, nodes : Array(SyntaxNode)) : Nil
      MultiAssignmentSourceValidator.new(revision, nodes).validate!
    end

    def self.validate_ownership!(
      revision : SourceRevision,
      nodes : Array(SyntaxNode),
      root : NodeRef,
      detached_parent_indices : Array(Int32) = [] of Int32,
    ) : Nil
      parent_index = Array(Int32).new(nodes.size, -1)
      nodes.each_with_index do |node, parent|
        node.children.each { |child| parent_index[child.index.to_i32] = parent.to_i32 }
      end
      detached_parent_indices.each { |index| parent_index[index] = -1 }
      source_index = IfChainSourceIndex.new(revision)
      sealed_if_chain_members = IfChainOwnershipValidator.new(revision, nodes, source_index).validate_ownership!
      prefix_loop_source_shape_validator = PrefixLoopSourceShapeValidator.new(
        revision,
        SyntaxSourceLayout.new(revision),
        nodes,
        source_index,
      )
      membership = StatementMembershipIndex.new(
        revision,
        nodes,
        root,
        parent_index,
        sealed_if_chain_members,
        prefix_loop_source_shape_validator,
      )
      MultiAssignmentOwnershipValidator.new(nodes, membership).validate_ownership!
    end
  end
end

describe "multi-assignment host integrity" do
  it "rejects a source-authentic type-name node in the RHS through public SyntaxTree.new" do
    error = expect_raises(ArgumentError) do
      multi_assignment_integrity_type_name_rhs_tree("a, b = Int32\n", "type-name-rhs-forgery")
    end
    error.message.not_nil!.should start_with("MultiAssign layout:")
  end

  it "keeps Proc and nominal declaration-body hosts explicitly Unsupported" do
    cases = {
      {"proc", "proc { a, b = 1, 2 }\n"},
      {"nominal-body", "class C\n  a, b = 1, 2\nend\n"},
    }

    cases.each do |label, source|
      parsed = multi_assignment_integrity_parse(source, label)
      parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{parsed.issue.try(&.message)}"
      parsed.tree.should be_nil
      parsed.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    end
  end

  it "rejects a source-authentic MultiAssign laundered out of a Proc body" do
    revision, nodes, root = multi_assignment_integrity_nested_forgery(
      "proc { a, b = true, false }\n",
      "proc-owner-forgery"
    )
    AdamasV2::MultiAssignmentValidatorProbe.validate_source!(revision, nodes)
    error = expect_raises(ArgumentError) do
      AdamasV2::MultiAssignmentValidatorProbe.validate_ownership!(revision, nodes, root)
    end
    error.message.not_nil!.should start_with("MultiAssign owner:")
  end

  it "rejects a source-authentic MultiAssign laundered out of an If body" do
    revision, nodes, root = multi_assignment_integrity_nested_forgery(
      "if true\n  a, b = true, false\nend\n",
      "if-owner-forgery"
    )
    AdamasV2::MultiAssignmentValidatorProbe.validate_source!(revision, nodes)
    error = expect_raises(ArgumentError) do
      AdamasV2::MultiAssignmentValidatorProbe.validate_ownership!(revision, nodes, root)
    end
    error.message.not_nil!.should start_with("MultiAssign owner:")
  end

  it "rejects a root MultiAssign whose target count consumes its first RHS child" do
    source = "a, b = 1, 2\n"
    parsed = multi_assignment_integrity_parse(source, "target-count-forgery")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    assignment = tree.nodes.find(&.kind.multi_assign?).not_nil!
    layout = assignment.multi_assignment_layout.not_nil!
    forged_layout = AdamasV2::MultiAssignmentLayout.new(3, layout.assignment_span)
    nodes = tree.nodes
    nodes[assignment.ref.index.to_i32] = multi_assignment_integrity_clone(assignment, layout: forged_layout)

    error = expect_raises(ArgumentError) do
      AdamasV2::MultiAssignmentValidatorProbe.validate_source!(tree.revision, nodes)
    end
    error.message.not_nil!.should start_with("MultiAssign layout:")
  end

  it "rejects an assignment span redirected to the target comma" do
    source = "a, b = 1, 2\n"
    parsed = multi_assignment_integrity_parse(source, "operator-span-forgery")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    assignment = tree.nodes.find(&.kind.multi_assign?).not_nil!
    layout = assignment.multi_assignment_layout.not_nil!
    comma = source.index(',').not_nil!.to_i64
    forged_layout = AdamasV2::MultiAssignmentLayout.new(
      layout.target_count,
      multi_assignment_integrity_span(tree.revision, comma, comma + 1)
    )
    nodes = tree.nodes
    nodes[assignment.ref.index.to_i32] = multi_assignment_integrity_clone(assignment, layout: forged_layout)

    error = expect_raises(ArgumentError) do
      AdamasV2::MultiAssignmentValidatorProbe.validate_source!(tree.revision, nodes)
    end
    error.message.not_nil!.should start_with("multi-assignment source association:")
  end

  it "rejects target children reordered independently of their source slots" do
    source = "a, b = 1, 2\n"
    parsed = multi_assignment_integrity_parse(source, "target-order-forgery")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    assignment = tree.nodes.find(&.kind.multi_assign?).not_nil!
    children = assignment.children
    children[0], children[1] = children[1], children[0]
    nodes = tree.nodes
    nodes[assignment.ref.index.to_i32] = multi_assignment_integrity_clone(assignment, children: children)

    expect_raises(ArgumentError) do
      AdamasV2::MultiAssignmentValidatorProbe.validate_source!(tree.revision, nodes)
    end
  end

  it "rejects a private method source after its visibility wrapper is dropped" do
    source = "private def m\n a, b = true, false\nend\n"
    parsed = multi_assignment_integrity_parse(source, "private-wrapper-forgery")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    method = tree.nodes.find(&.kind.method_def?).not_nil!

    error = expect_raises(ArgumentError) do
      AdamasV2::MultiAssignmentValidatorProbe.validate_ownership!(
        tree.revision,
        tree.nodes,
        method.ref,
        [method.ref.index.to_i32]
      )
    end
    error.message.not_nil!.should start_with("MultiAssign owner:")
  end
end
