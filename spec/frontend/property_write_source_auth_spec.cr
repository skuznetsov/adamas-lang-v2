require "../spec_helper"

private def property_write_source_auth_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("property-write-source-auth", "mem://property-write-source-auth/#{label}", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision).parse
end

private def property_write_source_auth_copy(
  node : AdamasV2::SyntaxNode,
  span : AdamasV2::SourceSpan,
  name : String?,
  children : Array(AdamasV2::NodeRef),
  call_form : AdamasV2::CallForm?,
  name_span : AdamasV2::SourceSpan?,
  kind : AdamasV2::SyntaxNodeKind? = nil,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind || node.kind,
    span,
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
    external_parameter_name: node.external_parameter_name,
    float_literal: node.float_literal,
  )
end

private def property_write_source_auth_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

private def property_write_source_auth_rebase_topologically(
  tree : AdamasV2::SyntaxTree,
  root_ref : AdamasV2::NodeRef,
  label : String,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  replacements = Hash(Int64, AdamasV2::SyntaxNode).new
  seen = Hash(Int64, Bool).new
  order = [] of Int64
  pending = [{root_ref, false}]

  until pending.empty?
    ref, expanded = pending.pop
    ref.validate_for!(tree.arena_id, tree.node_count)
    if expanded
      order << ref.index
      next
    end
    next if seen.has_key?(ref.index)

    seen[ref.index] = true
    candidate = yield tree.resolve(ref)
    replacements[ref.index] = candidate
    pending << {ref, true}
    candidate.children.reverse_each { |child| pending << {child, false} }
  end

  arena = AdamasV2::ArenaId.create(tree.revision, label)
  refs = Hash(Int64, AdamasV2::NodeRef).new
  order.each_with_index do |old_index, new_index|
    refs[old_index] = AdamasV2::NodeRef.new(arena, new_index.to_i64)
  end

  nodes = order.map do |old_index|
    original = replacements[old_index]
    children = original.children.map do |child|
      refs.fetch(child.index) { raise ArgumentError.new("property-write topological clone lost a child") }
    end
    AdamasV2::SyntaxNode.new(
      refs[old_index],
      original.kind,
      original.span,
      original.name,
      original.value,
      children,
      original.call_form,
      original.name_span,
      original.path_is_absolute,
      original.is_struct,
      original.is_abstract,
      original.visibility,
      original.end_span,
      original.integer_literal,
      original.block_parameters,
      original.header_span,
      original.multi_assignment_layout,
      external_parameter_name: original.external_parameter_name,
      float_literal: original.float_literal,
    )
  end

  AdamasV2::SyntaxTree.new(tree.revision, arena, refs[root_ref.index], nodes)
end

private def property_write_source_auth_rebase(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  label : String,
  &mutate : AdamasV2::SyntaxNode -> AdamasV2::SyntaxNode
) : AdamasV2::SyntaxTree
  old_nodes = tree.nodes
  arena = AdamasV2::ArenaId.create(revision, label)
  refs = Hash(Int64, AdamasV2::NodeRef).new
  old_nodes.each_with_index do |node, index|
    refs[node.ref.index] = AdamasV2::NodeRef.new(arena, index.to_i64)
  end

  rebind_span = ->(span : AdamasV2::SourceSpan?) do
    span.try { |source_span| AdamasV2::SourceSpan.new(revision, source_span.start_byte, source_span.end_byte) }
  end

  nodes = old_nodes.map do |original|
    candidate = yield original
    candidate_span = rebind_span.call(candidate.span).not_nil!
    candidate_name_span = rebind_span.call(candidate.name_span)
    children = candidate.children.map do |child|
      refs.fetch(child.index) { raise ArgumentError.new("property-write clone lost a child reference") }
    end
    block_parameters = candidate.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, rebind_span.call(parameter.name_span).not_nil!)
    end
    external = candidate.external_parameter_name.try do |metadata|
      AdamasV2::ExternalParameterNameMetadata.new(metadata.name, rebind_span.call(metadata.span).not_nil!)
    end

    AdamasV2::SyntaxNode.new(
      refs.fetch(original.ref.index) { raise ArgumentError.new("property-write clone lost a node reference") },
      candidate.kind,
      candidate_span,
      candidate.name,
      candidate.value,
      children,
      candidate.call_form,
      candidate_name_span,
      candidate.path_is_absolute,
      candidate.is_struct,
      candidate.is_abstract,
      candidate.visibility,
      rebind_span.call(candidate.end_span),
      candidate.integer_literal,
      block_parameters,
      rebind_span.call(candidate.header_span),
      candidate.multi_assignment_layout,
      external_parameter_name: external,
      float_literal: candidate.float_literal,
    )
  end

  root = refs.fetch(tree.root.index) { raise ArgumentError.new("property-write clone lost its root") }
  AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
end

private def property_write_source_auth_forged_receiver_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
) : AdamasV2::SyntaxTree
  writes = tree.nodes.select do |node|
    node.kind.call? && node.call_form.try(&.property_write?) == true
  end
  x_write = writes.find { |node| node.name == "x=" }.not_nil!
  y_write = writes.find { |node| node.name == "y=" }.not_nil!
  obj_ref = x_write.children[0]
  rhs_ref = y_write.children[0]
  value_ref = y_write.children[1]
  rhs = tree.resolve(rhs_ref)
  value = tree.resolve(value_ref)
  x_name_span = x_write.name_span.not_nil!
  y_name_span = y_write.name_span.not_nil!

  root = tree.resolve(tree.root)
  expression_root = root.kind.expressions?
  inner_ref = if expression_root
                x_write.ref
              else
                y_write.ref
              end
  outer_ref = if expression_root
                y_write.ref
              else
                x_write.ref
              end

  property_write_source_auth_rebase_topologically(tree, tree.root, label) do |node|
    if node.ref == inner_ref
      property_write_source_auth_copy(
        node,
        AdamasV2::SourceSpan.new(tree.revision, 0_i64, rhs.span.end_byte),
        "x=",
        [obj_ref, rhs_ref],
        AdamasV2::CallForm::PropertyWrite,
        x_name_span,
      )
    elsif node.ref == outer_ref
      property_write_source_auth_copy(
        node,
        AdamasV2::SourceSpan.new(tree.revision, 0_i64, value.span.end_byte),
        "y=",
        [inner_ref, value_ref],
        AdamasV2::CallForm::PropertyWrite,
        y_name_span,
      )
    elsif expression_root && node.ref == tree.root
      property_write_source_auth_copy(
        node,
        node.span,
        node.name,
        [outer_ref],
        node.call_form,
        node.name_span,
      )
    else
      node
    end
  end
end

private def property_write_source_auth_forged_assignment_receiver_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
) : AdamasV2::SyntaxTree
  assignment = tree.nodes.find do |node|
    node.kind.assign? && property_write_source_auth_text(tree, node) == "obj = state.value = value"
  end.not_nil!
  write = tree.nodes.find do |node|
    node.kind.call? && node.call_form.try(&.property_write?) == true &&
      property_write_source_auth_text(tree, node) == "state.value = value"
  end.not_nil!
  target_ref = assignment.children[0]
  receiver_ref = write.children[0]
  value_ref = write.children[1]
  receiver = tree.resolve(receiver_ref)
  value = tree.resolve(value_ref)
  selector_span = write.name_span.not_nil!

  property_write_source_auth_rebase_topologically(tree, tree.root, label) do |node|
    if node.ref == assignment.ref
      property_write_source_auth_copy(
        node,
        AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, value.span.end_byte),
        write.name,
        [write.ref, value_ref],
        AdamasV2::CallForm::PropertyWrite,
        selector_span,
        AdamasV2::SyntaxNodeKind::Call,
      )
    elsif node.ref == write.ref
      property_write_source_auth_copy(
        node,
        AdamasV2::SourceSpan.new(tree.revision, assignment.span.start_byte, receiver.span.end_byte),
        nil,
        [target_ref, receiver_ref],
        nil,
        nil,
        AdamasV2::SyntaxNodeKind::Assign,
      )
    else
      node
    end
  end
end

private def property_write_source_auth_forged_greedy_left_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
) : AdamasV2::SyntaxTree
  outer = tree.nodes.find do |node|
    node.kind.call? && node.call_form.try(&.operator?) == true && node.name == "+" &&
      property_write_source_auth_text(tree, node) == "a + state.value = b + c"
  end.not_nil!
  write = tree.nodes.find do |node|
    node.kind.call? && node.call_form.try(&.property_write?) == true &&
      property_write_source_auth_text(tree, node) == "state.value = b + c"
  end.not_nil!
  rhs_operator = tree.resolve(write.children[1])
  rhs_left = tree.resolve(rhs_operator.children[0])
  rhs_right = tree.resolve(rhs_operator.children[1])
  left = tree.resolve(outer.children[0])
  first_operator_span = outer.name_span.not_nil!
  second_operator_span = rhs_operator.name_span.not_nil!

  property_write_source_auth_rebase_topologically(tree, tree.root, label) do |node|
    if node.ref == write.ref
      property_write_source_auth_copy(
        node,
        AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, rhs_left.span.end_byte),
        node.name,
        [node.children[0], rhs_left.ref],
        node.call_form,
        node.name_span,
      )
    elsif node.ref == rhs_operator.ref
      property_write_source_auth_copy(
        node,
        AdamasV2::SourceSpan.new(tree.revision, left.span.start_byte, rhs_left.span.end_byte),
        node.name,
        [left.ref, write.ref],
        node.call_form,
        first_operator_span,
      )
    elsif node.ref == outer.ref
      property_write_source_auth_copy(
        node,
        AdamasV2::SourceSpan.new(tree.revision, left.span.start_byte, rhs_right.span.end_byte),
        node.name,
        [rhs_operator.ref, rhs_right.ref],
        node.call_form,
        second_operator_span,
      )
    else
      node
    end
  end
end

private def property_write_source_auth_forged_cast_receiver_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
) : AdamasV2::SyntaxTree
  write = tree.nodes.find do |node|
    node.kind.call? && node.call_form.try(&.property_write?) == true
  end.not_nil!
  cast = tree.nodes.find { |node| node.kind.cast? }.not_nil!
  cast_receiver = tree.resolve(cast.children[0])
  cast_target = cast.children[1]

  property_write_source_auth_rebase_topologically(tree, cast.ref, label) do |node|
    if node.ref == write.ref
      property_write_source_auth_copy(
        node,
        AdamasV2::SourceSpan.new(tree.revision, node.span.start_byte, cast_receiver.span.end_byte),
        node.name,
        [node.children[0], cast.children[0]],
        node.call_form,
        node.name_span,
      )
    elsif node.ref == cast.ref
      property_write_source_auth_copy(
        node,
        AdamasV2::SourceSpan.new(tree.revision, write.span.start_byte, node.span.end_byte),
        node.name,
        [write.ref, cast_target],
        nil,
        nil,
      )
    else
      node
    end
  end
end

private def property_write_source_auth_forged_ternary_condition_tree(
  tree : AdamasV2::SyntaxTree,
  label : String,
) : AdamasV2::SyntaxTree
  write = tree.nodes.find do |node|
    node.kind.call? && node.call_form.try(&.property_write?) == true
  end.not_nil!
  receiver_ref = write.children[0]
  ternary = tree.resolve(write.children[1])
  ternary.kind.ternary?.should be_true
  condition_ref, true_ref, false_ref = ternary.children
  condition = tree.resolve(condition_ref)
  true_arm = tree.resolve(true_ref)
  false_arm = tree.resolve(false_ref)

  property_write_source_auth_rebase_topologically(tree, tree.root, label) do |node|
    if node.ref == write.ref
      property_write_source_auth_copy(
        node,
        AdamasV2::SourceSpan.new(tree.revision, write.span.start_byte, condition.span.end_byte),
        node.name,
        [receiver_ref, condition_ref],
        node.call_form,
        node.name_span,
      )
    elsif node.ref == ternary.ref
      property_write_source_auth_copy(
        node,
        AdamasV2::SourceSpan.new(tree.revision, write.span.start_byte, false_arm.span.end_byte),
        nil,
        [write.ref, true_ref, false_ref],
        nil,
        nil,
      )
    elsif node.children.includes?(write.ref)
      property_write_source_auth_copy(
        node,
        node.span,
        node.name,
        node.children.map { |child| child == write.ref ? ternary.ref : child },
        node.call_form,
        node.name_span,
      )
    else
      node
    end
  end
end

describe "property-write source authentication" do
  it "rejects a forged `?=` selector that is not a complete identifier token" do
    source = "obj.x = 7_i32"
    parsed = property_write_source_auth_parse(source, "question-equals-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    source_with_question_equals = "obj.x?= 7_i32"
    source_with_question_equals.bytesize.should eq(source.bytesize)
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("property-write-source-auth", "mem://property-write-source-auth/forged-question-equals", "root"),
      source_with_question_equals.to_slice,
    )
    tree = parsed.tree.not_nil!
    selector_start = source.index("x").not_nil!.to_i64

    error = expect_raises(ArgumentError) do
      property_write_source_auth_rebase(tree, revision, "property-write-question-equals") do |node|
        if node.kind.call? && node.call_form.try(&.property_write?) == true
          property_write_source_auth_copy(
            node,
            AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte),
            "x?=",
            node.children,
            AdamasV2::CallForm::PropertyWrite,
            AdamasV2::SourceSpan.new(revision, selector_start, selector_start + 2),
          )
        else
          node
        end
      end
    end
    error.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")
  end

  it "rejects a forged line break between the selector and assignment token" do
    source = "obj.x = 7_i32"
    parsed = property_write_source_auth_parse(source, "line-break-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    source_with_line_break = "obj.x\n= 7_i32"
    source_with_line_break.bytesize.should eq(source.bytesize)
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("property-write-source-auth", "mem://property-write-source-auth/forged-line-break", "root"),
      source_with_line_break.to_slice,
    )

    error = expect_raises(ArgumentError) do
      property_write_source_auth_rebase(parsed.tree.not_nil!, revision, "property-write-line-break") { |node| node }
    end
    error.message.not_nil!.should contain("Call form or arity does not match the bounded grammar")
  end

  it "rejects a source-shaped setter receiver without grouping" do
    source = "obj.x = rhs.y = value"
    parsed = property_write_source_auth_parse(source, "nested-receiver-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    error = expect_raises(ArgumentError) do
      property_write_source_auth_forged_receiver_tree(parsed.tree.not_nil!, "property-write-receiver-association")
    end
    error.message.not_nil!.should contain("property write cannot be another setter's receiver without grouping")
  end

  it "rejects an ordinary assignment forged into a setter receiver" do
    source = "obj = state.value = value"
    parsed = property_write_source_auth_parse(source, "assignment-receiver-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    error = expect_raises(ArgumentError) do
      property_write_source_auth_forged_assignment_receiver_tree(parsed.tree.not_nil!, "property-write-assignment-receiver")
    end
    error.message.not_nil!.should contain("assignment cannot be a property-write receiver without grouping")
  end

  it "rejects a setter forged as the receiver of a dedicated postfix cast" do
    source = "obj.value = rhs.as(Int32)"
    parsed = property_write_source_auth_parse(source, "cast-receiver-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    error = expect_raises(ArgumentError) do
      property_write_source_auth_forged_cast_receiver_tree(parsed.tree.not_nil!, "property-write-cast-receiver")
    end
    error.message.not_nil!.should contain("property write cannot be a dedicated postfix receiver without grouping")
  end

  it "admits an explicitly grouped setter before a dedicated postfix cast" do
    parsed = property_write_source_auth_parse("(obj.value = rhs).as(Int32)", "grouped-cast-receiver")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    tree.nodes.any? { |node| node.kind.cast? }.should be_true
    tree.nodes.any? { |node| node.call_form.try(&.property_write?) == true }.should be_true
  end

  it "rejects a greedy setter RHS split into a later left-associated operator" do
    source = "class Probe\n  def run(a, state, b, c)\n    a + state.value = b + c\n  end\nend\n"
    parsed = property_write_source_auth_parse(source, "greedy-left-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    error = expect_raises(ArgumentError) do
      property_write_source_auth_forged_greedy_left_tree(parsed.tree.not_nil!, "property-write-greedy-left")
    end
    error.message.not_nil!.should contain("property write must remain the right operand of a following binary operator")
  end

  it "rejects a setter forged as an ungrouped ternary condition" do
    source = "def run(state, b, c)\n  state.value = b ? c : d\nend\n"
    parsed = property_write_source_auth_parse(source, "ternary-condition-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    tree = parsed.tree.not_nil!
    write = tree.nodes.find do |node|
      node.kind.call? && node.call_form.try(&.property_write?) == true
    end.not_nil!
    tree.resolve(write.children[1]).kind.ternary?.should be_true

    error = expect_raises(ArgumentError) do
      property_write_source_auth_forged_ternary_condition_tree(tree, "property-write-ternary-condition")
    end
    error.message.not_nil!.should contain("property write cannot be a ternary condition without grouping")
  end
end
