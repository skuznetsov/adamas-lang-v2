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
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  span : AdamasV2::SourceSpan = node.span,
  name : String? = node.name,
  value : String? = node.value,
  call_form : AdamasV2::CallForm? = node.call_form,
  name_span : AdamasV2::SourceSpan? = node.name_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    span,
    name,
    value,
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

private def multi_assignment_integrity_mixed_target_tree(
  source : String,
  label : String,
  first_kind : AdamasV2::SyntaxNodeKind,
  first_name : String,
  second_kind : AdamasV2::SyntaxNodeKind,
  second_name : String,
) : Tuple(AdamasV2::SourceRevision, Array(AdamasV2::SyntaxNode), AdamasV2::NodeRef)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multi-assignment-integrity", "mem://multi-assignment/integrity/#{label}", "root"),
    source.to_slice
  )
  first_start = source.index(first_name).not_nil!.to_i64
  second_start = source.index(second_name).not_nil!.to_i64
  first_value_start = source.index("true").not_nil!.to_i64
  second_value_start = source.index("false").not_nil!.to_i64
  assignment_start = source.index('=').not_nil!.to_i64
  builder = AdamasV2::SyntaxArenaBuilder.new(revision, AdamasV2::ParseBudget.new)
  first_target = builder.append(
    first_kind,
    multi_assignment_integrity_span(revision, first_start, first_start + first_name.bytesize.to_i64),
    name: first_name
  )
  second_target = builder.append(
    second_kind,
    multi_assignment_integrity_span(revision, second_start, second_start + second_name.bytesize.to_i64),
    name: second_name
  )
  first_value = builder.append(
    AdamasV2::SyntaxNodeKind::BoolLiteral,
    multi_assignment_integrity_span(revision, first_value_start, first_value_start + "true".bytesize.to_i64),
    value: "true"
  )
  second_value = builder.append(
    AdamasV2::SyntaxNodeKind::BoolLiteral,
    multi_assignment_integrity_span(revision, second_value_start, second_value_start + "false".bytesize.to_i64),
    value: "false"
  )
  assignment = multi_assignment_integrity_span(revision, assignment_start, assignment_start + 1)
  multi_assign = builder.append(
    AdamasV2::SyntaxNodeKind::MultiAssign,
    multi_assignment_integrity_span(revision, first_start, second_value_start + "false".bytesize.to_i64),
    children: [first_target, second_target, first_value, second_value],
    multi_assignment_layout: AdamasV2::MultiAssignmentLayout.new(2, assignment)
  )
  {revision, builder.nodes_snapshot, multi_assign}
end

private def multi_assignment_integrity_replace_node(
  nodes : Array(AdamasV2::SyntaxNode),
  original : AdamasV2::SyntaxNode,
  replacement : AdamasV2::SyntaxNode,
) : Array(AdamasV2::SyntaxNode)
  updated = nodes.dup
  updated[original.ref.index.to_i32] = replacement
  updated
end

private def multi_assignment_integrity_copy_subtree(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
  builder : AdamasV2::SyntaxArenaBuilder,
) : AdamasV2::NodeRef
  children = node.children.map do |ref|
    multi_assignment_integrity_copy_subtree(tree, tree.resolve(ref), builder)
  end
  builder.append(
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
    node.external_parameter_name,
    node.float_literal,
  )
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
      source_index = IfChainSourceIndex.new(revision)
      owner_root = nodes.last?.try(&.ref) || root
      exception_handler_owner = ExceptionHandlerOwnershipValidator.new(
        revision,
        nodes,
        owner_root,
        ExceptionHandlerSourceIndex.new(revision),
      )
      exception_handler_owner.validate_ownership!(parent_index)
      sealed_if_chain_members = IfChainOwnershipValidator.new(revision, nodes, source_index).validate_ownership!
      layout = SyntaxSourceLayout.new(revision)
      prefix_loop_source_shape_validator = PrefixLoopSourceShapeValidator.new(
        revision,
        layout,
        nodes,
        source_index,
      )
      call_block_source_shape_validator = CallBlockSourceShapeValidator.new(revision, layout, nodes)
      call_block_owner = CallBlockOwnerValidator.new(
        revision,
        nodes,
        root,
        call_block_source_shape_validator,
        [] of VisibilityReceiverMethodOwnerFact?,
        prefix_loop_source_shape_validator,
      )
      call_block_owner.validate_ownership!(parent_index)
      detached_parent_indices.each { |index| parent_index[index] = -1 }
      membership = StatementMembershipIndex.new(
        revision,
        nodes,
        root,
        parent_index,
        sealed_if_chain_members,
        prefix_loop_source_shape_validator,
        exception_handler_owner,
        call_block_owner.common_owner_route_mask,
      )
      MultiAssignmentOwnershipValidator.new(nodes, membership).validate_ownership!
    end
  end
end

describe "multi-assignment host integrity" do
  it "accepts source-authentic mixed local and instance-variable target leaves in either order" do
    cases = {
      {"@field, local = true, false\n", AdamasV2::SyntaxNodeKind::InstanceVariable, "@field", AdamasV2::SyntaxNodeKind::Var, "local"},
      {"local, @field = true, false\n", AdamasV2::SyntaxNodeKind::Var, "local", AdamasV2::SyntaxNodeKind::InstanceVariable, "@field"},
    }

    cases.each_with_index do |(source, first_kind, first_name, second_kind, second_name), index|
      revision, nodes, root = multi_assignment_integrity_mixed_target_tree(
        source,
        "mixed-target-positive-#{index}",
        first_kind,
        first_name,
        second_kind,
        second_name
      )
      AdamasV2::MultiAssignmentValidatorProbe.validate_source!(revision, nodes)
      AdamasV2::SyntaxTree.new(revision, root.owner, root, nodes)

      assignment = nodes[root.index.to_i32]
      assignment.kind.multi_assign?.should be_true
      layout = assignment.multi_assignment_layout.not_nil!
      layout.target_count.should eq(2)
      assignment.children.size.should eq(4)
      targets = assignment.children.first(2).map { |ref| nodes[ref.index.to_i32] }
      targets.map(&.kind).should eq([first_kind, second_kind])
      targets.map { |target| target.name.not_nil! }.should eq([first_name, second_name])
      targets.each do |target|
        target.children.should be_empty
        target.value.should be_nil
        target.name_span.should be_nil
        target.call_form.should be_nil
      end
      assignment.span.start_byte.should eq(source.index(first_name).not_nil!.to_i64)
      assignment.span.end_byte.should eq(source.index("false").not_nil!.to_i64 + "false".bytesize.to_i64)
      layout.assignment_span.start_byte.should eq(source.index('=').not_nil!.to_i64)
      layout.assignment_span.end_byte.should eq(layout.assignment_span.start_byte + 1)
    end
  end

  it "rejects forged mixed-target leaf spelling, span, payload, kind, metadata, and children" do
    source = "local, @field = true, false\n"
    revision, nodes, root = multi_assignment_integrity_mixed_target_tree(
      source,
      "mixed-target-forgeries",
      AdamasV2::SyntaxNodeKind::Var,
      "local",
      AdamasV2::SyntaxNodeKind::InstanceVariable,
      "@field"
    )
    assignment = nodes[root.index.to_i32]
    instance_target = nodes[assignment.children[1].index.to_i32]
    local_target = nodes[assignment.children[0].index.to_i32]

    forged_targets = {
      multi_assignment_integrity_clone(instance_target, name: "@other"),
      multi_assignment_integrity_clone(
        instance_target,
        span: multi_assignment_integrity_span(revision, instance_target.span.start_byte, instance_target.span.end_byte - 1)
      ),
      multi_assignment_integrity_clone(instance_target, value: "@field"),
      multi_assignment_integrity_clone(instance_target, kind: AdamasV2::SyntaxNodeKind::Var),
      multi_assignment_integrity_clone(instance_target, kind: AdamasV2::SyntaxNodeKind::ClassVariable),
      multi_assignment_integrity_clone(instance_target, call_form: AdamasV2::CallForm::Receiver),
      multi_assignment_integrity_clone(instance_target, name_span: instance_target.span),
      multi_assignment_integrity_clone(instance_target, children: [local_target.ref]),
      multi_assignment_integrity_clone(local_target, kind: AdamasV2::SyntaxNodeKind::InstanceVariable),
    }

    forged_targets.each_with_index do |forged_target, index|
      target_to_replace = index == forged_targets.size - 1 ? local_target : instance_target
      forged_nodes = multi_assignment_integrity_replace_node(nodes, target_to_replace, forged_target)
      error = expect_raises(ArgumentError) do
        AdamasV2::MultiAssignmentValidatorProbe.validate_source!(revision, forged_nodes)
      end
      (error.message.not_nil!.starts_with?("MultiAssign layout:") ||
        error.message.not_nil!.starts_with?("multi-assignment source association:")).should be_true,
        "forged mixed target #{index} must fail at source validation"
    end
  end

  it "keeps CVar targets and missing target commas outside the mixed local/IVar contract" do
    cvar_source = "@@shared, local = true, false\n"
    cvar_revision, cvar_nodes, _ = multi_assignment_integrity_mixed_target_tree(
      cvar_source,
      "class-variable-target",
      AdamasV2::SyntaxNodeKind::ClassVariable,
      "@@shared",
      AdamasV2::SyntaxNodeKind::Var,
      "local"
    )
    expect_raises(ArgumentError) do
      AdamasV2::MultiAssignmentValidatorProbe.validate_source!(cvar_revision, cvar_nodes)
    end

    missing_comma_source = "@field local = true, false\n"
    missing_comma_revision, missing_comma_nodes, _ = multi_assignment_integrity_mixed_target_tree(
      missing_comma_source,
      "missing-target-comma",
      AdamasV2::SyntaxNodeKind::InstanceVariable,
      "@field",
      AdamasV2::SyntaxNodeKind::Var,
      "local"
    )
    expect_raises(ArgumentError) do
      AdamasV2::MultiAssignmentValidatorProbe.validate_source!(missing_comma_revision, missing_comma_nodes)
    end
  end

  it "rejects a source-authentic type-name node in the RHS through public SyntaxTree.new" do
    error = expect_raises(ArgumentError) do
      multi_assignment_integrity_type_name_rhs_tree("a, b = Int32\n", "type-name-rhs-forgery")
    end
    error.message.not_nil!.should start_with("MultiAssign layout:")
  end

  it "rejects a source-authentic CallBlock MultiAssign when its owner is dropped from a public tree" do
    source = <<-CRYSTAL
      class CallBlockMultiAssignmentOwnerProbe
        def run
          @receiver.each() do |child|
            child_start, child_end = child, child
          end
        end
      end
    CRYSTAL
    parsed = multi_assignment_integrity_parse(source, "call-block-owner-drop")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    assignment = tree.nodes.find(&.kind.multi_assign?).not_nil!
    tree.nodes.any?(&.kind.call_with_block?).should be_true

    builder = AdamasV2::SyntaxArenaBuilder.new(tree.revision, AdamasV2::ParseBudget.new)
    detached_root = multi_assignment_integrity_copy_subtree(tree, assignment, builder)
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, builder.arena_id, detached_root, builder.nodes_snapshot)
    end
    error.message.not_nil!.should start_with("MultiAssign owner:")
  end

  it "admits an ordinary call named proc while keeping ProcLiteral and nominal bodies Unsupported" do
    ordinary_call_source = <<-CRYSTAL
      class ProcNamedCallBlockProbe
        def run
          captured = 7
          proc { a, b = captured, captured }
        end
      end
    CRYSTAL
    ordinary_call = multi_assignment_integrity_parse(ordinary_call_source, "ordinary-call-named-proc")
    ordinary_call.status.should eq(AdamasV2::ParseStatus::Complete), ordinary_call.issue.try(&.message)
    ordinary_call.issue.should be_nil
    ordinary_tree = ordinary_call.tree.not_nil!
    ordinary_tree.nodes.count(&.kind.call_with_block?).should eq(1)
    ordinary_tree.nodes.any? { |node| node.kind.call? && node.name == "proc" }.should be_true
    ordinary_tree.nodes.count(&.kind.multi_assign?).should eq(1)
    assignment = ordinary_tree.nodes.find(&.kind.multi_assign?).not_nil!
    layout = assignment.multi_assignment_layout.not_nil!
    captured = ordinary_tree.resolve(assignment.children[layout.target_count])
    captured.kind.var?.should be_true
    captured.name.should eq("captured")
    forged_captured = multi_assignment_integrity_clone(
      captured,
      kind: AdamasV2::SyntaxNodeKind::Call,
      call_form: AdamasV2::CallForm::Implicit,
      name_span: captured.span,
    )
    forged_nodes = multi_assignment_integrity_replace_node(ordinary_tree.nodes, captured, forged_captured)
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(ordinary_tree.revision, ordinary_tree.arena_id, ordinary_tree.root, forged_nodes)
    end
    error.message.not_nil!.should contain("implicit Call for bound local captured must be a Var")

    proc_literal_scalar_source = "class ProcLiteralHostProbe\n  def run\n    callback = ->(seed : Int32) { values.each { |value| local = value } }\n  end\nend\n"
    proc_literal_scalar = multi_assignment_integrity_parse(proc_literal_scalar_source, "proc-literal-call-block-scalar")
    proc_literal_scalar.status.should eq(AdamasV2::ParseStatus::Complete), proc_literal_scalar.issue.try(&.message)
    proc_literal_scalar.issue.should be_nil

    proc_literal_source = "class ProcLiteralHostProbe\n  def run\n    callback = ->(seed : Int32) { values.each { |value| local_left, local_right = value, seed } }\n  end\nend\n"
    cases = {
      {"proc-literal", proc_literal_source},
      {"nominal-body", "class C\n  a, b = 1, 2\nend\n"},
    }

    cases.each do |label, source|
      parsed = multi_assignment_integrity_parse(source, label)
      parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{parsed.issue.try(&.message)}"
      parsed.tree.should be_nil
      parsed.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    end
  end

  it "rejects a source-authentic MultiAssign after an ordinary CallBlock owner is dropped" do
    revision, nodes, root = multi_assignment_integrity_nested_forgery(
      "proc { a, b = true, false }\n",
      "ordinary-call-block-owner-forgery"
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
