require "../spec_helper"

private enum AssignmentAssociationForgeryMode
  IndexWriteOnOperatorRight
  IndexWriteOnOperatorLeft
  AssignOnOperatorRight
  OpAssignOnOperatorRight
end

private def assignment_adversary_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("assignment-association-adversary", "mem://assignment-association/adversary", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def assignment_adversary_index_method(expression : String) : String
  "class AssignmentAssociationAdversary\n  def write(items : Array(Int32), value : Int32) : Int32\n    #{expression}\n  end\nend\n"
end

private def assignment_adversary_local_method(expression : String) : String
  "class AssignmentLocalAssociationAdversary\n  def write(first : Int32, second : Int32, value : Int32) : Int32\n    #{expression}\n  end\nend\n"
end

module AdamasV2
  # Test-only local source/shape precondition for nodes synthesized by the
  # adversary. SyntaxTree's own per-node validator remains the authority.
  def self.assignment_adversary_local_shape_passes?(
    revision : SourceRevision,
    node : SyntaxNode,
    children : Array(SyntaxNode),
    nodes : Array(SyntaxNode),
  ) : Bool
    layout = SyntaxSourceLayout.new(revision)
    case node.kind
    when .call?
      if node.call_form == CallForm::IndexWrite
        return false unless children.size == 3 && node.name == "[]=" && node.value.nil? &&
                            node.integer_literal.nil? && node.span.start_byte == children[0].span.start_byte &&
                            node.span.end_byte == children[2].span.end_byte
        layout.valid_index_write_layout?(
          children[0].span,
          children[1].span,
          node.name_span,
          node.span,
          children[2].span,
          children[1],
          nodes,
        )
      else
        return false unless children.size == 2 && node.name == "+" && node.call_form == CallForm::Operator &&
                            node.value.nil? && node.integer_literal.nil? &&
                            node.span.start_byte == children[0].span.start_byte && node.span.end_byte == children[1].span.end_byte
        operator_span = node.name_span
        return false unless operator_span
        operator_start = layout.skip_horizontal_only(children[0].span.end_byte, children[1].span.start_byte)
        operator_start == operator_span.start_byte && layout.span_matches?(operator_span, "+") &&
          layout.skip_horizontal_only(operator_span.end_byte, children[1].span.start_byte) == children[1].span.start_byte
      end
    when .assign?
      children.size == 2 && node.name.nil? && node.name_span.nil? && node.call_form.nil? &&
        node.span.start_byte == children[0].span.start_byte && node.span.end_byte == children[1].span.end_byte &&
        layout.valid_horizontal_assignment_layout?(node.span, children[0].span, children[1].span)
    when .op_assign?
      return false unless children.size == 2 && node.name && node.name.in?("+", "-", "*") && node.name_span &&
                          node.call_form.nil? && node.value.nil? && node.integer_literal.nil? &&
                          node.span.start_byte == children[0].span.start_byte && node.span.end_byte == children[1].span.end_byte
      target, value = children
      operator_span = node.name_span.not_nil!
      return false unless layout.span_matches?(operator_span, node.name.not_nil! + "=")
      operator_start = layout.skip_horizontal_only(target.span.end_byte, operator_span.start_byte)
      operator_start == operator_span.start_byte &&
        layout.skip_horizontal_only(operator_span.end_byte, value.span.start_byte) == value.span.start_byte
    else
      false
    end
  end
end

private class AssignmentAssociationTreeForgery
  @original : AdamasV2::SyntaxTree
  @revision : AdamasV2::SourceRevision
  @arena_id : AdamasV2::ArenaId
  @target_source : String
  @target_expression_start : Int64
  @target_expression_ref : AdamasV2::NodeRef
  @mode : AssignmentAssociationForgeryMode
  @nodes : Array(AdamasV2::SyntaxNode)
  @mapped_refs : Hash(AdamasV2::NodeRef, AdamasV2::NodeRef)
  @generated_refs : Array(AdamasV2::NodeRef)

  def initialize(
    seed_source : String,
    target_source : String,
    seed_expression : String,
    target_expression : String,
    @mode : AssignmentAssociationForgeryMode,
  )
    raise "adversary sources must have equal byte length" unless seed_source.bytesize == target_source.bytesize
    raise "adversary expressions must have equal byte length" unless seed_expression.bytesize == target_expression.bytesize

    parsed = assignment_adversary_parse(seed_source)
    raise "seed source did not parse completely: #{parsed.issue.try(&.message)}" unless parsed.status == AdamasV2::ParseStatus::Complete
    @original = parsed.tree || raise "seed parse did not publish a tree"

    seed_start = seed_source.index(seed_expression).try(&.to_i64) || raise "seed expression missing"
    @target_expression_start = target_source.index(target_expression).try(&.to_i64) || raise "target expression missing"
    raise "same-length fixture moved the expression" unless seed_start == @target_expression_start

    expression_end = seed_start + seed_expression.bytesize.to_i64
    expression_node = @original.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == "+" &&
        node.span.start_byte == seed_start && node.span.end_byte == expression_end
    end
    @target_expression_ref = expression_node.try(&.ref) || raise "seed operator root missing"

    @target_source = target_source
    @revision = AdamasV2::SourceRevision.capture(@original.revision.unit, target_source.to_slice)
    @arena_id = AdamasV2::ArenaId.create(@revision, "assignment-source-association-adversary")
    @nodes = [] of AdamasV2::SyntaxNode
    @mapped_refs = Hash(AdamasV2::NodeRef, AdamasV2::NodeRef).new
    @generated_refs = [] of AdamasV2::NodeRef
  end

  def build : AdamasV2::SyntaxTree
    root = copy_ref(@original.root)
    assert_generated_local_shapes!
    AdamasV2::SyntaxTree.new(@revision, @arena_id, root, @nodes)
  end

  private def copy_ref(ref : AdamasV2::NodeRef) : AdamasV2::NodeRef
    if mapped = @mapped_refs[ref]?
      return mapped
    end

    if ref == @target_expression_ref
      replacement = build_replacement
      @mapped_refs[ref] = replacement
      return replacement
    end

    node = @original.resolve(ref)
    children = node.children.map { |child| copy_ref(child) }
    copied = append_existing(node, children)
    @mapped_refs[ref] = copied
    copied
  end

  private def build_replacement : AdamasV2::NodeRef
    original_root = @original.resolve(@target_expression_ref)
    root_children = original_root.children
    inner_operator = @original.resolve(root_children[0])
    inner_children = inner_operator.children

    case @mode
    when .index_write_on_operator_right?
      left = copy_ref(inner_children[0])
      read = @original.resolve(inner_children[1])
      receiver = copy_ref(read.children[0])
      index = copy_ref(read.children[1])
      value = copy_ref(root_children[1])
      write = append_index_write(receiver, index, value)
      append_plus(left, write, required_name_span(inner_operator))
    when .index_write_on_operator_left?
      read = @original.resolve(inner_children[0])
      receiver = copy_ref(read.children[0])
      index = copy_ref(read.children[1])
      value = copy_ref(inner_children[1])
      write = append_index_write(receiver, index, value)
      right = copy_ref(root_children[1])
      append_plus(write, right, required_name_span(original_root))
    when .assign_on_operator_right?
      left = copy_ref(inner_children[0])
      target = copy_ref(inner_children[1])
      value = copy_ref(root_children[1])
      assignment = append_assignment(target, value)
      append_plus(left, assignment, required_name_span(inner_operator))
    when .op_assign_on_operator_right?
      left = copy_ref(inner_children[0])
      target = copy_ref(inner_children[1])
      value = copy_ref(root_children[1])
      operator_start = @target_source.index("+=").try(&.to_i64) || raise "target compound assignment operator missing"
      assignment = append_op_assignment(
        target,
        value,
        AdamasV2::SourceSpan.new(@revision, operator_start, operator_start + 2)
      )
      append_plus(left, assignment, required_name_span(inner_operator))
    else
      raise "unexpected assignment-association forgery mode"
    end
  end

  private def append_index_write(
    receiver_ref : AdamasV2::NodeRef,
    index_ref : AdamasV2::NodeRef,
    value_ref : AdamasV2::NodeRef,
  ) : AdamasV2::NodeRef
    receiver = node_for_new_ref(receiver_ref)
    value = node_for_new_ref(value_ref)
    anchor = AdamasV2::SourceSpan.new(@revision, receiver.span.end_byte, receiver.span.end_byte)
    append_new(
      AdamasV2::SyntaxNodeKind::Call,
      receiver.span.start_byte,
      value.span.end_byte,
      [receiver_ref, index_ref, value_ref],
      name: "[]=",
      call_form: AdamasV2::CallForm::IndexWrite,
      name_span: anchor
    )
  end

  private def append_assignment(target_ref : AdamasV2::NodeRef, value_ref : AdamasV2::NodeRef) : AdamasV2::NodeRef
    target = node_for_new_ref(target_ref)
    value = node_for_new_ref(value_ref)
    append_new(
      AdamasV2::SyntaxNodeKind::Assign,
      target.span.start_byte,
      value.span.end_byte,
      [target_ref, value_ref]
    )
  end

  private def append_op_assignment(
    target_ref : AdamasV2::NodeRef,
    value_ref : AdamasV2::NodeRef,
    operator_span : AdamasV2::SourceSpan,
  ) : AdamasV2::NodeRef
    target = node_for_new_ref(target_ref)
    value = node_for_new_ref(value_ref)
    append_new(
      AdamasV2::SyntaxNodeKind::OpAssign,
      target.span.start_byte,
      value.span.end_byte,
      [target_ref, value_ref],
      name: "+",
      name_span: operator_span
    )
  end

  private def append_plus(
    left_ref : AdamasV2::NodeRef,
    right_ref : AdamasV2::NodeRef,
    operator_span : AdamasV2::SourceSpan,
  ) : AdamasV2::NodeRef
    left = node_for_new_ref(left_ref)
    right = node_for_new_ref(right_ref)
    append_new(
      AdamasV2::SyntaxNodeKind::Call,
      left.span.start_byte,
      right.span.end_byte,
      [left_ref, right_ref],
      name: "+",
      call_form: AdamasV2::CallForm::Operator,
      name_span: operator_span
    )
  end

  private def append_new(
    kind : AdamasV2::SyntaxNodeKind,
    start_byte : Int64,
    end_byte : Int64,
    children : Array(AdamasV2::NodeRef),
    name : String? = nil,
    call_form : AdamasV2::CallForm? = nil,
    name_span : AdamasV2::SourceSpan? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena_id, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref,
      kind,
      AdamasV2::SourceSpan.new(@revision, start_byte, end_byte),
      name,
      nil,
      children,
      call_form,
      name_span
    )
    @generated_refs << ref
    ref
  end

  private def append_existing(node : AdamasV2::SyntaxNode, children : Array(AdamasV2::NodeRef)) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena_id, @nodes.size.to_i64)
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, rebind_span(parameter.name_span))
    end
    @nodes << AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      rebind_span(node.span),
      node.name,
      node.value,
      children,
      node.call_form,
      rebind_optional_span(node.name_span),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      rebind_optional_span(node.end_span),
      node.integer_literal,
      parameters,
      rebind_optional_span(node.header_span)
    )
    ref
  end

  private def assert_generated_local_shapes! : Nil
    @generated_refs.each do |ref|
      node = node_for_new_ref(ref)
      children = node.children.map { |child| node_for_new_ref(child) }
      unless AdamasV2.assignment_adversary_local_shape_passes?(@revision, node, children, @nodes)
        raise "forged node failed its local source shape/layout precondition"
      end
    end
  end

  private def node_for_new_ref(ref : AdamasV2::NodeRef) : AdamasV2::SyntaxNode
    @nodes[ref.index.to_i32]
  end

  private def required_name_span(node : AdamasV2::SyntaxNode) : AdamasV2::SourceSpan
    span = node.name_span || raise "seed operator has no name span"
    rebind_span(span)
  end

  private def rebind_span(span : AdamasV2::SourceSpan) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, span.start_byte, span.end_byte)
  end

  private def rebind_optional_span(span : AdamasV2::SourceSpan?) : AdamasV2::SourceSpan?
    span ? rebind_span(span) : nil
  end
end

private def expect_assignment_association_rejection(
  label : String,
  seed_expression : String,
  target_expression : String,
  mode : AssignmentAssociationForgeryMode,
  local_method : Bool = false,
) : Nil
  seed_source = local_method ? assignment_adversary_local_method(seed_expression) : assignment_adversary_index_method(seed_expression)
  target_source = local_method ? assignment_adversary_local_method(target_expression) : assignment_adversary_index_method(target_expression)
  forgery = AssignmentAssociationTreeForgery.new(seed_source, target_source, seed_expression, target_expression, mode)

  error = expect_raises(ArgumentError) { forgery.build }
  # SyntaxTree runs all node-local shape/layout validators before the
  # assignment-association walk, so this prefix proves the forged nodes passed
  # those earlier checks and that the new association obligation rejected the
  # otherwise well-shaped tree.
  error.message.not_nil!.should start_with("assignment source association:"), label
end

describe "public-tree assignment source association" do
  it "rejects an IndexWrite forged as the right operand of an ungrouped plus" do
    expect_assignment_association_rejection(
      "IndexWrite cannot be hidden on an operator RHS",
      "items[0] + items[1] + value",
      "items[0] + items[1] = value",
      AssignmentAssociationForgeryMode::IndexWriteOnOperatorRight
    )
  end

  it "rejects an IndexWrite forged as the left operand before the source plus" do
    expect_assignment_association_rejection(
      "IndexWrite cannot claim an earlier equals while leaving the plus outside",
      "items[0] + value + items[1]",
      "items[0] = value + items[1]",
      AssignmentAssociationForgeryMode::IndexWriteOnOperatorLeft
    )
  end

  it "rejects a local Assign forged as an ungrouped operator RHS" do
    expect_assignment_association_rejection(
      "Assign cannot be hidden on an operator RHS",
      "first + second + value",
      "first + second = value",
      AssignmentAssociationForgeryMode::AssignOnOperatorRight,
      local_method: true
    )
  end

  it "rejects an OpAssign forged as an ungrouped operator RHS" do
    expect_assignment_association_rejection(
      "Assign cannot be hidden on an operator RHS",
      "first + second +  value",
      "first + second += value",
      AssignmentAssociationForgeryMode::OpAssignOnOperatorRight,
      local_method: true
    )
  end

  it "keeps parser-produced direct and Pin-valid grouped assignments constructible" do
    {
      {"direct index assignment", assignment_adversary_index_method("items[0] = value")},
      {"grouped index assignment operand", assignment_adversary_index_method("items[0] + (items[1] = value)")},
    }.each do |label, source|
      parsed = assignment_adversary_parse(source)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{parsed.issue.try(&.message)}"
      tree = parsed.tree.not_nil!
      round_trip = AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
      round_trip.node_count.should eq(tree.node_count), label
      if label == "direct index assignment"
        round_trip.nodes.count { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::IndexWrite }.should eq(1)
      else
        round_trip.nodes.any? { |node| node.kind.expressions_paren? }.should be_true, label
        round_trip.nodes.any? { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::IndexWrite }.should be_true, label
      end
    end
  end

  it "keeps the local assignment-layout guard for a borrowed RHS endpoint" do
    source = "first = value + other"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("assignment-association-layout", "mem://assignment-association/layout", "root"),
      source.to_slice
    )
    arena = AdamasV2::ArenaId.create(revision, "assignment-layout-control")
    target_end = "first".bytesize.to_i64
    other_start = source.index("other").not_nil!.to_i64
    other_end = other_start + "other".bytesize.to_i64

    target_ref = AdamasV2::NodeRef.new(arena, 0_i64)
    value_ref = AdamasV2::NodeRef.new(arena, 1_i64)
    assign_ref = AdamasV2::NodeRef.new(arena, 2_i64)
    target = AdamasV2::SyntaxNode.new(
      target_ref,
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SourceSpan.new(revision, 0_i64, target_end),
      "first",
      nil,
      [] of AdamasV2::NodeRef
    )
    borrowed_value = AdamasV2::SyntaxNode.new(
      value_ref,
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SourceSpan.new(revision, other_start, other_end),
      "other",
      nil,
      [] of AdamasV2::NodeRef
    )
    forged_assign = AdamasV2::SyntaxNode.new(
      assign_ref,
      AdamasV2::SyntaxNodeKind::Assign,
      AdamasV2::SourceSpan.new(revision, 0_i64, source.bytesize.to_i64),
      nil,
      nil,
      [target_ref, value_ref]
    )

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, assign_ref, [target, borrowed_value, forged_assign])
    end
    error.message.not_nil!.should contain("Assign nodes require a source-owned variable target")
  end
end

private enum AssignmentPostfixForgeryMode
  IndexReadOwnsIndexWrite
  ReceiverCallOwnsIndexWrite
  IndexReadOwnsAssign
  IndexReadOwnsOpAssign
end

private def assignment_postfix_index_method(expression : String) : String
  "class AssignmentPostfixAssociationAdversary\n  def write(items : Array(Int32), value : Array(Int32)) : Int32\n    #{expression}\n  end\nend\n"
end

private def assignment_postfix_local_method(expression : String) : String
  "class AssignmentPostfixLocalAssociationAdversary\n  def write(first : Int32, value : Array(Int32)) : Int32\n    #{expression}\n  end\nend\n"
end

module AdamasV2
  # The generated postfix and assignment nodes each pass their own exact
  # source-layout predicates. The forged association is the only changed fact.
  def self.assignment_postfix_adversary_local_shape_passes?(
    revision : SourceRevision,
    node : SyntaxNode,
    children : Array(SyntaxNode),
    nodes : Array(SyntaxNode),
  ) : Bool
    if node.kind.assign? || node.kind.op_assign?
      return assignment_adversary_local_shape_passes?(revision, node, children, nodes)
    end
    return false unless node.kind.call?

    if node.call_form == CallForm::IndexWrite
      return assignment_adversary_local_shape_passes?(revision, node, children, nodes)
    end

    layout = SyntaxSourceLayout.new(revision)
    if node.call_form == CallForm::IndexRead
      return false unless children.size >= 1 && node.name == "[]" && node.value.nil? && node.integer_literal.nil? &&
                          node.name_span && node.name_span.not_nil!.start_byte == node.name_span.not_nil!.end_byte
      receiver = children.first
      arguments = children[1..]
      name_span = node.name_span.not_nil!
      last_argument_end = arguments.last?.try(&.span.end_byte) || receiver.span.end_byte
      node.span.start_byte == receiver.span.start_byte && node.span.end_byte > last_argument_end &&
        node.span.end_byte <= revision.byte_size && revision.byte_at(node.span.end_byte - 1) == ']'.ord.to_u8 &&
        name_span.start_byte == receiver.span.end_byte &&
        layout.valid_index_read_layout?(receiver.span, arguments, name_span, node.span, false, nodes)
    elsif node.call_form.try(&.receiver?) == true
      return false unless children.size == 1 && node.name == "size" && node.name_span && node.value.nil? &&
                          node.integer_literal.nil?
      receiver = children.first
      name_span = node.name_span.not_nil!
      dot = layout.skip_syntax_trivia(receiver.span.end_byte, name_span.start_byte)
      return false unless dot
      node.span.start_byte == receiver.span.start_byte && node.span.end_byte == name_span.end_byte &&
        layout.span_matches?(name_span, "size") && layout.valid_identifier_spelling?("size") && dot == name_span.start_byte - 1 &&
        revision.byte_at(dot) == '.'.ord.to_u8 &&
        layout.skip_syntax_trivia(dot + 1, name_span.start_byte) == name_span.start_byte
    else
      false
    end
  end
end

private class AssignmentPostfixTreeForgery
  @original : AdamasV2::SyntaxTree
  @revision : AdamasV2::SourceRevision
  @arena_id : AdamasV2::ArenaId
  @source : String
  @expression_start : Int64
  @target_ref : AdamasV2::NodeRef
  @mode : AssignmentPostfixForgeryMode
  @nodes : Array(AdamasV2::SyntaxNode)
  @mapped_refs : Hash(AdamasV2::NodeRef, AdamasV2::NodeRef)
  @generated_refs : Array(AdamasV2::NodeRef)

  def initialize(@source : String, expression : String, @mode : AssignmentPostfixForgeryMode, local_target : Bool = false)
    parsed = assignment_adversary_parse(@source)
    raise "postfix seed did not parse completely: #{parsed.issue.try(&.message)}" unless parsed.status == AdamasV2::ParseStatus::Complete
    @original = parsed.tree || raise "postfix seed parse did not publish a tree"
    @expression_start = @source.index(expression).try(&.to_i64) || raise "postfix expression missing"
    expression_end = @expression_start + expression.bytesize.to_i64

    @target_ref = @original.nodes.find do |candidate|
      next false unless candidate.span.start_byte == @expression_start && candidate.span.end_byte == expression_end
      case @mode
      when .index_read_owns_index_write?, .receiver_call_owns_index_write?
        candidate.kind.call? && candidate.call_form == AdamasV2::CallForm::IndexWrite
      when .index_read_owns_assign?
        candidate.kind.assign?
      when .index_read_owns_op_assign?
        candidate.kind.op_assign?
      end
    end.try(&.ref) || raise "postfix assignment seed node missing"

    @revision = AdamasV2::SourceRevision.capture(@original.revision.unit, @source.to_slice)
    @arena_id = AdamasV2::ArenaId.create(@revision, "assignment-postfix-association-adversary")
    @nodes = [] of AdamasV2::SyntaxNode
    @mapped_refs = Hash(AdamasV2::NodeRef, AdamasV2::NodeRef).new
    @generated_refs = [] of AdamasV2::NodeRef
  end

  def build : AdamasV2::SyntaxTree
    root = copy_ref(@original.root)
    assert_generated_local_shapes!
    AdamasV2::SyntaxTree.new(@revision, @arena_id, root, @nodes)
  end

  private def copy_ref(ref : AdamasV2::NodeRef) : AdamasV2::NodeRef
    if mapped = @mapped_refs[ref]?
      return mapped
    end
    if ref == @target_ref
      replacement = build_replacement
      @mapped_refs[ref] = replacement
      return replacement
    end

    node = @original.resolve(ref)
    children = node.children.map { |child| copy_ref(child) }
    copied = append_existing(node, children)
    @mapped_refs[ref] = copied
    copied
  end

  private def build_replacement : AdamasV2::NodeRef
    root = @original.resolve(@target_ref)
    children = root.children
    case @mode
    when .index_read_owns_index_write?
      rhs = @original.resolve(children[2])
      raise "index-write seed RHS is not an IndexRead" unless rhs.kind.call? && rhs.call_form == AdamasV2::CallForm::IndexRead && rhs.children.size == 2
      write = append_index_write(copy_ref(children[0]), copy_ref(children[1]), copy_ref(rhs.children[0]))
      append_index_read(write, copy_ref(rhs.children[1]), rhs.span.end_byte)
    when .receiver_call_owns_index_write?
      rhs = @original.resolve(children[2])
      raise "index-write seed RHS is not a receiver call" unless rhs.kind.call? && rhs.call_form.try(&.receiver?) == true && rhs.name == "size" && rhs.children.size == 1 && rhs.name_span
      write = append_index_write(copy_ref(children[0]), copy_ref(children[1]), copy_ref(rhs.children[0]))
      append_receiver_call(write, rebind_span(rhs.name_span.not_nil!))
    when .index_read_owns_assign?
      rhs = @original.resolve(children[1])
      raise "Assign seed RHS is not an IndexRead" unless rhs.kind.call? && rhs.call_form == AdamasV2::CallForm::IndexRead && rhs.children.size == 2
      assign = append_assign(copy_ref(children[0]), copy_ref(rhs.children[0]))
      append_index_read(assign, copy_ref(rhs.children[1]), rhs.span.end_byte)
    when .index_read_owns_op_assign?
      rhs = @original.resolve(children[1])
      raise "OpAssign seed RHS is not an IndexRead" unless rhs.kind.call? && rhs.call_form == AdamasV2::CallForm::IndexRead && rhs.children.size == 2
      operator_span = root.name_span || raise "OpAssign seed operator span missing"
      op_assign = append_op_assign(copy_ref(children[0]), copy_ref(rhs.children[0]), rebind_span(operator_span), root.name || raise "OpAssign seed operator missing")
      append_index_read(op_assign, copy_ref(rhs.children[1]), rhs.span.end_byte)
    else
      raise "unexpected postfix-association forgery mode"
    end
  end

  private def append_index_write(receiver_ref : AdamasV2::NodeRef, index_ref : AdamasV2::NodeRef, value_ref : AdamasV2::NodeRef) : AdamasV2::NodeRef
    receiver = node_for_new_ref(receiver_ref)
    value = node_for_new_ref(value_ref)
    anchor = AdamasV2::SourceSpan.new(@revision, receiver.span.end_byte, receiver.span.end_byte)
    append_new(AdamasV2::SyntaxNodeKind::Call, receiver.span.start_byte, value.span.end_byte,
      [receiver_ref, index_ref, value_ref], name: "[]=", call_form: AdamasV2::CallForm::IndexWrite, name_span: anchor)
  end

  private def append_index_read(receiver_ref : AdamasV2::NodeRef, index_ref : AdamasV2::NodeRef, source_end_byte : Int64) : AdamasV2::NodeRef
    receiver = node_for_new_ref(receiver_ref)
    index = node_for_new_ref(index_ref)
    raise "IndexRead source close is not the original closing bracket" unless source_end_byte > index.span.end_byte && @revision.byte_at(source_end_byte - 1) == ']'.ord.to_u8
    anchor = AdamasV2::SourceSpan.new(@revision, receiver.span.end_byte, receiver.span.end_byte)
    append_new(AdamasV2::SyntaxNodeKind::Call, receiver.span.start_byte, source_end_byte,
      [receiver_ref, index_ref], name: "[]", call_form: AdamasV2::CallForm::IndexRead, name_span: anchor)
  end

  private def append_receiver_call(receiver_ref : AdamasV2::NodeRef, name_span : AdamasV2::SourceSpan) : AdamasV2::NodeRef
    receiver = node_for_new_ref(receiver_ref)
    append_new(AdamasV2::SyntaxNodeKind::Call, receiver.span.start_byte, name_span.end_byte,
      [receiver_ref], name: "size", call_form: AdamasV2::CallForm::Receiver, name_span: name_span)
  end

  private def append_assign(target_ref : AdamasV2::NodeRef, value_ref : AdamasV2::NodeRef) : AdamasV2::NodeRef
    target = node_for_new_ref(target_ref)
    value = node_for_new_ref(value_ref)
    append_new(AdamasV2::SyntaxNodeKind::Assign, target.span.start_byte, value.span.end_byte, [target_ref, value_ref])
  end

  private def append_op_assign(target_ref : AdamasV2::NodeRef, value_ref : AdamasV2::NodeRef, operator_span : AdamasV2::SourceSpan, operator : String) : AdamasV2::NodeRef
    target = node_for_new_ref(target_ref)
    value = node_for_new_ref(value_ref)
    append_new(AdamasV2::SyntaxNodeKind::OpAssign, target.span.start_byte, value.span.end_byte,
      [target_ref, value_ref], name: operator, name_span: operator_span)
  end

  private def append_new(kind : AdamasV2::SyntaxNodeKind, start_byte : Int64, end_byte : Int64,
                         children : Array(AdamasV2::NodeRef), name : String? = nil,
                         call_form : AdamasV2::CallForm? = nil,
                         name_span : AdamasV2::SourceSpan? = nil) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena_id, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(ref, kind, AdamasV2::SourceSpan.new(@revision, start_byte, end_byte),
      name, nil, children, call_form, name_span)
    @generated_refs << ref
    ref
  end

  private def append_existing(node : AdamasV2::SyntaxNode, children : Array(AdamasV2::NodeRef)) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena_id, @nodes.size.to_i64)
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, rebind_span(parameter.name_span))
    end
    @nodes << AdamasV2::SyntaxNode.new(ref, node.kind, rebind_span(node.span), node.name, node.value,
      children, node.call_form, rebind_optional_span(node.name_span), node.path_is_absolute, node.is_struct,
      node.is_abstract, node.visibility, rebind_optional_span(node.end_span), node.integer_literal, parameters,
      rebind_optional_span(node.header_span))
    ref
  end

  private def assert_generated_local_shapes! : Nil
    @generated_refs.each do |ref|
      node = node_for_new_ref(ref)
      children = node.children.map { |child| node_for_new_ref(child) }
      unless AdamasV2.assignment_postfix_adversary_local_shape_passes?(@revision, node, children, @nodes)
        raise "forged postfix node failed its local source shape/layout precondition"
      end
    end
  end

  private def node_for_new_ref(ref : AdamasV2::NodeRef) : AdamasV2::SyntaxNode
    @nodes[ref.index.to_i32]
  end

  private def rebind_span(span : AdamasV2::SourceSpan) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, span.start_byte, span.end_byte)
  end

  private def rebind_optional_span(span : AdamasV2::SourceSpan?) : AdamasV2::SourceSpan?
    span ? rebind_span(span) : nil
  end
end

private def expect_postfix_association_rejection(source : String, expression : String, mode : AssignmentPostfixForgeryMode, local_target : Bool = false) : Nil
  forgery = AssignmentPostfixTreeForgery.new(source, expression, mode, local_target)
  error = expect_raises(ArgumentError) { forgery.build }
  error.message.not_nil!.should start_with("assignment source association:")
end

private def assert_postfix_control_constructs(
  source : String,
  expression : String,
  expected_form : AdamasV2::CallForm,
) : Nil
  parsed = assignment_adversary_parse(source)
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  round_trip = AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
  expression_start = source.index(expression).not_nil!.to_i64
  root_expression = round_trip.nodes.find do |node|
    node.kind.call? && node.call_form == expected_form &&
      node.span.start_byte == expression_start && node.span.end_byte == expression_start + expression.bytesize.to_i64
  end
  root_expression.should_not be_nil
  receiver = round_trip.resolve(root_expression.not_nil!.children.first)
  receiver.kind.expressions_paren?.should be_true
  receiver.children.any? do |child|
    nested = round_trip.resolve(child)
    nested.kind.assign? || (nested.kind.call? && nested.call_form == AdamasV2::CallForm::IndexWrite)
  end.should be_true
  round_trip.node_count.should eq(tree.node_count)
end

describe "assignment precedence beneath postfix receivers" do
  it "rejects a source IndexWrite rehomed as an IndexRead receiver" do
    source = assignment_postfix_index_method("items[0] = value[1]")
    expect_postfix_association_rejection(source, "items[0] = value[1]", AssignmentPostfixForgeryMode::IndexReadOwnsIndexWrite)
  end

  it "rejects a source IndexWrite rehomed as a receiver-call receiver" do
    source = assignment_postfix_index_method("items[0] = value.size")
    expect_postfix_association_rejection(source, "items[0] = value.size", AssignmentPostfixForgeryMode::ReceiverCallOwnsIndexWrite)
  end

  it "rejects a local Assign rehomed as an IndexRead receiver" do
    source = assignment_postfix_local_method("first = value[1]")
    expect_postfix_association_rejection(source, "first = value[1]", AssignmentPostfixForgeryMode::IndexReadOwnsAssign, local_target: true)
  end

  it "rejects a local OpAssign rehomed as an IndexRead receiver" do
    source = assignment_postfix_local_method("first += value[1]")
    expect_postfix_association_rejection(source, "first += value[1]", AssignmentPostfixForgeryMode::IndexReadOwnsOpAssign, local_target: true)
  end

  it "keeps explicit grouping valid before postfix indexing and receiver calls" do
    index_expression = "(items[0] = value)[1]"
    index_source = assignment_postfix_index_method(index_expression)
    assert_postfix_control_constructs(index_source, index_expression, AdamasV2::CallForm::IndexRead)

    receiver_expression = "(items[0] = value).size"
    receiver_source = assignment_postfix_index_method(receiver_expression)
    assert_postfix_control_constructs(receiver_source, receiver_expression, AdamasV2::CallForm::Receiver)
  end
end

module AdamasV2
  # Test-only bridge: production shape classes are private to AdamasV2, so the
  # external spec invokes those same local validators through this module method.
  def self.assignment_postfix_adversary_validate_generated_shape!(
    revision : SourceRevision,
    node : SyntaxNode,
    children : Array(SyntaxNode),
    nodes : Array(SyntaxNode),
  ) : Nil
    validator = SyntaxNodeShapeValidator.new(revision, nodes)
    input = SyntaxNodeShapeInput.new(revision, node, children, [] of SyntaxNode)
    validator.validate!(input)
  end
end

private enum DedicatedPostfixAssociationForgeryMode
  AssignOnNilPredicateReceiver
  AssignOnNilableCastReceiver
  AssignOnCastReceiver
  AssignOnReadInstanceVarReceiver
end

private class DedicatedPostfixAssociationTreeForgery
  @original : AdamasV2::SyntaxTree
  @revision : AdamasV2::SourceRevision
  @arena_id : AdamasV2::ArenaId
  @source : String
  @expression_start : Int64
  @target_ref : AdamasV2::NodeRef
  @mode : DedicatedPostfixAssociationForgeryMode
  @nodes : Array(AdamasV2::SyntaxNode)
  @mapped_refs : Hash(AdamasV2::NodeRef, AdamasV2::NodeRef)
  @generated_refs : Array(AdamasV2::NodeRef)

  def initialize(@source : String, expression : String, @mode : DedicatedPostfixAssociationForgeryMode)
    parsed = assignment_adversary_parse(@source)
    raise "dedicated-postfix seed did not parse completely: #{parsed.issue.try(&.message)}" unless parsed.status == AdamasV2::ParseStatus::Complete
    @original = parsed.tree || raise "dedicated-postfix seed did not publish a tree"
    @expression_start = @source.index(expression).try(&.to_i64) || raise "dedicated-postfix expression missing"
    expression_end = @expression_start + expression.bytesize.to_i64

    @target_ref = @original.nodes.find do |candidate|
      next false unless candidate.span.start_byte == @expression_start && candidate.span.end_byte == expression_end
      candidate.kind.assign?
    end.try(&.ref) || raise "dedicated-postfix assignment seed node missing"

    @revision = AdamasV2::SourceRevision.capture(@original.revision.unit, @source.to_slice)
    @arena_id = AdamasV2::ArenaId.create(@revision, "assignment-dedicated-postfix-association-adversary")
    @nodes = [] of AdamasV2::SyntaxNode
    @mapped_refs = Hash(AdamasV2::NodeRef, AdamasV2::NodeRef).new
    @generated_refs = [] of AdamasV2::NodeRef
  end

  def build : AdamasV2::SyntaxTree
    root = copy_ref(@original.root)
    assert_generated_local_shapes!
    AdamasV2::SyntaxTree.new(@revision, @arena_id, root, @nodes)
  end

  private def copy_ref(ref : AdamasV2::NodeRef) : AdamasV2::NodeRef
    if mapped = @mapped_refs[ref]?
      return mapped
    end
    if ref == @target_ref
      replacement = build_replacement
      @mapped_refs[ref] = replacement
      return replacement
    end

    node = @original.resolve(ref)
    children = node.children.map { |child| copy_ref(child) }
    copied = append_existing(node, children)
    @mapped_refs[ref] = copied
    copied
  end

  private def build_replacement : AdamasV2::NodeRef
    root = @original.resolve(@target_ref)
    children = root.children

    postfix = @original.resolve(children[1])
    expected_kind = case @mode
                    when .assign_on_nil_predicate_receiver?
                      AdamasV2::SyntaxNodeKind::NilPredicate
                    when .assign_on_nilable_cast_receiver?
                      AdamasV2::SyntaxNodeKind::NilableCast
                    when .assign_on_cast_receiver?
                      AdamasV2::SyntaxNodeKind::Cast
                    when .assign_on_read_instance_var_receiver?
                      AdamasV2::SyntaxNodeKind::ReadInstanceVar
                    else
                      raise "unexpected dedicated-postfix forgery mode"
                    end
    raise "assignment seed RHS has unexpected dedicated postfix kind" unless postfix.kind == expected_kind

    receiver_ref = postfix.children.first
    target_ref = copy_ref(children[0])
    assignment_ref = append_assign(target_ref, copy_ref(receiver_ref))
    forged_postfix_children = [assignment_ref] + postfix.children.skip(1).map { |child| copy_ref(child) }
    append_clone(postfix, forged_postfix_children, node_for_new_ref(assignment_ref).span.start_byte, postfix.span.end_byte)
  end

  private def append_assign(target_ref : AdamasV2::NodeRef, value_ref : AdamasV2::NodeRef) : AdamasV2::NodeRef
    target = node_for_new_ref(target_ref)
    value = node_for_new_ref(value_ref)
    append_new(AdamasV2::SyntaxNodeKind::Assign, target.span.start_byte, value.span.end_byte, [target_ref, value_ref])
  end

  private def append_clone(
    original : AdamasV2::SyntaxNode,
    children : Array(AdamasV2::NodeRef),
    start_byte : Int64,
    end_byte : Int64,
  ) : AdamasV2::NodeRef
    append_new(original.kind, start_byte, end_byte, children,
      name: original.name, value: original.value, call_form: original.call_form,
      name_span: rebind_optional_span(original.name_span), path_is_absolute: original.path_is_absolute,
      is_struct: original.is_struct, is_abstract: original.is_abstract, visibility: original.visibility,
      end_span: rebind_optional_span(original.end_span), integer_literal: original.integer_literal,
      block_parameters: original.block_parameters.map do |parameter|
        AdamasV2::BlockParameterMetadata.new(parameter.name, rebind_span(parameter.name_span))
      end,
      header_span: rebind_optional_span(original.header_span))
  end

  private def append_new(
    kind : AdamasV2::SyntaxNodeKind,
    start_byte : Int64,
    end_byte : Int64,
    children : Array(AdamasV2::NodeRef),
    name : String? = nil,
    value : String? = nil,
    call_form : AdamasV2::CallForm? = nil,
    name_span : AdamasV2::SourceSpan? = nil,
    path_is_absolute : Bool = false,
    is_struct : Bool = false,
    is_abstract : Bool = false,
    visibility : AdamasV2::DeclarationVisibility? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
    integer_literal : AdamasV2::IntegerLiteralPayload? = nil,
    block_parameters : Array(AdamasV2::BlockParameterMetadata) = [] of AdamasV2::BlockParameterMetadata,
    header_span : AdamasV2::SourceSpan? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena_id, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(ref, kind, AdamasV2::SourceSpan.new(@revision, start_byte, end_byte),
      name, value, children, call_form, name_span, path_is_absolute, is_struct, is_abstract, visibility,
      end_span, integer_literal, block_parameters, header_span)
    @generated_refs << ref
    ref
  end

  private def append_existing(node : AdamasV2::SyntaxNode, children : Array(AdamasV2::NodeRef)) : AdamasV2::NodeRef
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, rebind_span(parameter.name_span))
    end
    ref = AdamasV2::NodeRef.new(@arena_id, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(ref, node.kind, rebind_span(node.span), node.name, node.value,
      children, node.call_form, rebind_optional_span(node.name_span), node.path_is_absolute,
      node.is_struct, node.is_abstract, node.visibility, rebind_optional_span(node.end_span),
      node.integer_literal, parameters, rebind_optional_span(node.header_span))
    ref
  end

  private def assert_generated_local_shapes! : Nil
    @generated_refs.each do |ref|
      node = node_for_new_ref(ref)
      children = node.children.map { |child| node_for_new_ref(child) }
      if node.kind.assign?
        unless AdamasV2.assignment_adversary_local_shape_passes?(@revision, node, children, @nodes)
          raise "forged assignment failed its local source shape/layout precondition"
        end
      elsif node.kind.call? && node.call_form == AdamasV2::CallForm::IndexWrite
        unless AdamasV2.assignment_postfix_adversary_local_shape_passes?(@revision, node, children, @nodes)
          raise "forged IndexWrite failed its local source shape/layout precondition"
        end
      else
        AdamasV2.assignment_postfix_adversary_validate_generated_shape!(@revision, node, children, @nodes)
      end
    end
  end

  private def node_for_new_ref(ref : AdamasV2::NodeRef) : AdamasV2::SyntaxNode
    @nodes[ref.index.to_i32]
  end

  private def rebind_span(span : AdamasV2::SourceSpan) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, span.start_byte, span.end_byte)
  end

  private def rebind_optional_span(span : AdamasV2::SourceSpan?) : AdamasV2::SourceSpan?
    span ? rebind_span(span) : nil
  end
end

private def expect_dedicated_postfix_association_rejection(
  source : String,
  expression : String,
  mode : DedicatedPostfixAssociationForgeryMode,
) : Nil
  forgery = DedicatedPostfixAssociationTreeForgery.new(source, expression, mode)
  error = expect_raises(ArgumentError) { forgery.build }
  error.message.not_nil!.should start_with("assignment source association:")
end

private def assert_dedicated_postfix_rhs(source : String, expression : String, expected_kind : AdamasV2::SyntaxNodeKind) : Nil
  parsed = assignment_adversary_parse(source)
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  assignment = tree.nodes.find do |node|
    node.kind.assign? && node.span.start_byte == source.index(expression).not_nil!.to_i64 &&
      node.span.end_byte == source.index(expression).not_nil!.to_i64 + expression.bytesize.to_i64
  end
  assignment.should_not be_nil
  rhs = tree.resolve(assignment.not_nil!.children[1])
  rhs.kind.should eq(expected_kind)
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes).node_count.should eq(tree.node_count)
end

private def assert_grouped_dedicated_postfix(source : String, expression : String, expected_kind : AdamasV2::SyntaxNodeKind) : Nil
  parsed = assignment_adversary_parse(source)
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  start = source.index(expression).not_nil!.to_i64
  postfix = tree.nodes.find do |node|
    node.kind == expected_kind && node.span.start_byte == start && node.span.end_byte == start + expression.bytesize.to_i64
  end
  postfix.should_not be_nil
  receiver = tree.resolve(postfix.not_nil!.children.first)
  receiver.kind.expressions_paren?.should be_true
  tree.resolve(receiver.children.first).kind.assign?.should be_true
  AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes).node_count.should eq(tree.node_count)
end

describe "assignment association beneath dedicated postfix receivers" do
  it "rejects local Assign at each dedicated postfix receiver edge" do
    cases = [
      {"first = value.nil?", AdamasV2::SyntaxNodeKind::NilPredicate, DedicatedPostfixAssociationForgeryMode::AssignOnNilPredicateReceiver},
      {"first = value.as?(Int32)", AdamasV2::SyntaxNodeKind::NilableCast, DedicatedPostfixAssociationForgeryMode::AssignOnNilableCastReceiver},
      {"first = value.as(Int32)", AdamasV2::SyntaxNodeKind::Cast, DedicatedPostfixAssociationForgeryMode::AssignOnCastReceiver},
      {"first = value.@field", AdamasV2::SyntaxNodeKind::ReadInstanceVar, DedicatedPostfixAssociationForgeryMode::AssignOnReadInstanceVarReceiver},
    ]
    cases.each do |(expression, kind, mode)|
      source = assignment_postfix_local_method(expression)
      assert_dedicated_postfix_rhs(source, expression, kind)
      expect_dedicated_postfix_association_rejection(source, expression, mode)
    end
  end

  it "keeps explicit grouping around assignment valid for dedicated postfixes" do
    controls = [
      {"(first = value).nil?", AdamasV2::SyntaxNodeKind::NilPredicate},
      {"(first = value).as?(Int32)", AdamasV2::SyntaxNodeKind::NilableCast},
      {"(first = value).as(Int32)", AdamasV2::SyntaxNodeKind::Cast},
      {"(first = value).@field", AdamasV2::SyntaxNodeKind::ReadInstanceVar},
    ]
    controls.each do |(expression, kind)|
      assert_grouped_dedicated_postfix(assignment_postfix_local_method(expression), expression, kind)
    end
  end
end
