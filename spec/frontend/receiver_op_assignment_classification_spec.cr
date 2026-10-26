require "../spec_helper"

private def receiver_op_assignment_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-op-assignment-spec", "mem://receiver-op-assignment/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_op_assignment_text(tree : AdamasV2::SyntaxTree, span : AdamasV2::SourceSpan) : String
  span.validate_for!(tree.revision)
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def receiver_op_assignment_expect_complete(source : String, label : String) : AdamasV2::SyntaxTree
  result = receiver_op_assignment_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should be_nil
  result.tree.should_not be_nil
  result.root.should_not be_nil
  result.tree.not_nil!
end

describe "receiver property compound-assignment classification" do
  it "publishes a source-owned getter target for every admitted compound operator" do
    {
      {"//=", "//"}, {"**=", "**"}, {"<<=", "<<"}, {">>=", ">>"},
      {"||=", "||"}, {"&&=", "&&"}, {"&+=", "&+"}, {"&-=", "&-"}, {"&*=", "&*"},
      {"+=", "+"}, {"-=", "-"}, {"*=", "*"}, {"/=", "/"}, {"%=", "%"},
      {"|=", "|"}, {"&=", "&"}, {"^=", "^"},
    }.each_with_index do |(spelling, stem), index|
      expression = "frame.next_require #{spelling} 1"
      source = "class ReceiverOpAssignmentProbe\n  def update(frame : Frame) : Int32\n    #{expression}\n  end\nend\n"
      tree = receiver_op_assignment_expect_complete(source, "operator-#{index}")
      writes = tree.nodes.select(&.kind.op_assign?)
      writes.size.should eq(1), spelling
      write = writes.first
      write.children.size.should eq(2), spelling
      write.name.should eq(stem), spelling
      receiver_op_assignment_text(tree, write.span).should eq(expression), spelling

      target = tree.resolve(write.children[0])
      target.kind.should eq(AdamasV2::SyntaxNodeKind::Call), spelling
      target.call_form.should eq(AdamasV2::CallForm::Receiver), spelling
      target.name.should eq("next_require"), spelling
      target.children.size.should eq(1), spelling
      receiver_op_assignment_text(tree, target.span).should eq("frame.next_require"), spelling
      target_name_span = target.name_span.not_nil!
      receiver_op_assignment_text(tree, target_name_span).should eq("next_require"), spelling
      receiver = tree.resolve(target.children.first)
      receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var), spelling
      receiver.name.should eq("frame"), spelling
      receiver_op_assignment_text(tree, receiver.span).should eq("frame"), spelling

      value = tree.resolve(write.children[1])
      value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), spelling
      receiver_op_assignment_text(tree, value.span).should eq("1"), spelling
      write.span.start_byte.should eq(target.span.start_byte), spelling
      write.span.end_byte.should eq(value.span.end_byte), spelling
      operator_span = write.name_span.not_nil!
      receiver_op_assignment_text(tree, operator_span).should eq(spelling), spelling
      operator_span.start_byte.should eq(source.index(spelling).not_nil!.to_i64), spelling
      operator_span.end_byte.should eq(operator_span.start_byte + spelling.bytesize.to_i64), spelling
      tree.nodes.none? do |node|
        node.kind.call? && node.call_form == AdamasV2::CallForm::PropertyWrite
      end.should be_true, spelling
    end
  end

  it "keeps Pin's postfix precedence and full RHS for property compound assignment" do
    add_source = "class ReceiverOpAssignmentProbe\n  def update(a : Int32, b : Int32, c : Int32, state : State)\n    a + state.depth += b + c\n  end\nend\n"
    add_tree = receiver_op_assignment_expect_complete(add_source, "postfix-add-rhs")
    add_expression = "a + state.depth += b + c"
    outer_add = add_tree.nodes.find do |node|
      node.kind.call? && node.name == "+" && receiver_op_assignment_text(add_tree, node.span) == add_expression
    end.not_nil!
    outer_add.children.size.should eq(2)
    add_left = add_tree.resolve(outer_add.children[0])
    add_left.kind.var?.should be_true
    add_left.name.should eq("a")
    compound = add_tree.resolve(outer_add.children[1])
    compound.kind.op_assign?.should be_true
    compound.name.should eq("+")
    compound_value = add_tree.resolve(compound.children[1])
    compound_value.kind.call?.should be_true
    compound_value.name.should eq("+")
    receiver_op_assignment_text(add_tree, compound_value.span).should eq("b + c")

    or_source = "class ReceiverOpAssignmentProbe\n  def update(a : Bool, b : Int32, state : State)\n    a || state.depth += b\n  end\nend\n"
    or_tree = receiver_op_assignment_expect_complete(or_source, "postfix-or-rhs")
    outer_or = or_tree.nodes.find do |node|
      node.kind.or? && receiver_op_assignment_text(or_tree, node.span) == "a || state.depth += b"
    end.not_nil!
    outer_or.children.size.should eq(2)
    or_left = or_tree.resolve(outer_or.children[0])
    or_left.kind.var?.should be_true
    or_left.name.should eq("a")
    or_right = or_tree.resolve(outer_or.children[1])
    or_right.kind.op_assign?.should be_true

    nested_source = "class ReceiverOpAssignmentProbe\n  def update(state : State, other : State, c : Int32)\n    state.depth += other.depth += c\n  end\nend\n"
    nested_tree = receiver_op_assignment_expect_complete(nested_source, "nested-property-rhs")
    nested_outer = nested_tree.nodes.find do |node|
      node.kind.op_assign? && receiver_op_assignment_text(nested_tree, node.span) == "state.depth += other.depth += c"
    end.not_nil!
    nested_inner = nested_tree.resolve(nested_outer.children[1])
    nested_inner.kind.op_assign?.should be_true
    nested_target = nested_tree.resolve(nested_inner.children[0])
    nested_target.kind.call?.should be_true
    nested_target.call_form.should eq(AdamasV2::CallForm::Receiver)
    nested_receiver = nested_tree.resolve(nested_target.children.first)
    nested_receiver.name.should eq("other")

    grouped_source = "class ReceiverOpAssignmentProbe\n  def update(state : State, rhs : Int32)\n    (state.depth += rhs).next\n  end\nend\n"
    grouped_tree = receiver_op_assignment_expect_complete(grouped_source, "grouped-property-chain")
    chained_call = grouped_tree.nodes.find do |node|
      node.kind.call? && node.name == "next" && receiver_op_assignment_text(grouped_tree, node.span) == "(state.depth += rhs).next"
    end.not_nil!
    chained_call.call_form.should eq(AdamasV2::CallForm::Receiver)
    grouped_receiver = grouped_tree.resolve(chained_call.children.first)
    grouped_receiver.kind.expressions_paren?.should be_true
    grouped_receiver.children.size.should eq(1)
    grouped_tree.resolve(grouped_receiver.children.first).kind.op_assign?.should be_true
  end

  it "admits a receiver property compound assignment inside an until body" do
    source = "class ReceiverOpAssignmentProbe\n  def update(frame : Frame, stop : Bool) : Int32\n    until stop\n      frame.next_require += 1\n      break\n    end\n    0\n  end\nend\n"
    tree = receiver_op_assignment_expect_complete(source, "until-body")
    assignment = tree.nodes.find(&.kind.op_assign?).not_nil!
    target = tree.resolve(assignment.children.first)
    target.call_form.should eq(AdamasV2::CallForm::Receiver)
    tree.nodes.any?(&.kind.until?).should be_true
  end

  it "stores a side-effectful receiver and RHS once in the OpAssign tree" do
    source = "class ReceiverOpAssignmentProbe\n  def update : Int32\n    factory().depth += rhs()\n  end\nend\n"
    tree = receiver_op_assignment_expect_complete(source, "side-effect-once")
    assignment = tree.nodes.find(&.kind.op_assign?).not_nil!
    getter = tree.resolve(assignment.children.first)
    getter.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    getter.call_form.should eq(AdamasV2::CallForm::Receiver)
    getter.children.size.should eq(1)
    receiver = tree.resolve(getter.children.first)
    receiver.kind.call?.should be_true
    receiver.name.should eq("factory")
    receiver_op_assignment_text(tree, receiver.span).should eq("factory()")
    tree.nodes.count { |node| node.kind.call? && node.name == "factory" }.should eq(1)
    tree.nodes.count { |node| node.kind.call? && node.name == "rhs" }.should eq(1)
    tree.nodes.count { |node| node.kind.call? && node.name == "depth" }.should eq(1)
  end

  it "preserves plain property assignment as PropertyWrite" do
    source = "class ReceiverOpAssignmentProbe\n  def update(frame : Frame) : Int32\n    frame.next_require = 1\n  end\nend\n"
    tree = receiver_op_assignment_expect_complete(source, "plain-property-write")
    tree.nodes.none?(&.kind.op_assign?).should be_true
    writes = tree.nodes.select { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::PropertyWrite }
    writes.size.should eq(1)
    writes.first.name.should eq("next_require=")
    writes.first.children.size.should eq(2)
  end

  it "keeps getter parentheses, arguments, and grouping of the whole property outside the target grammar" do
    {
      {"parenthesized-getter", "frame.depth() += 1"},
      {"argument-getter", "frame.depth(1) += 1"},
      {"grouped-property", "(frame.depth) += 1"},
    }.each do |label, expression|
      source = "class ReceiverOpAssignmentProbe\n  def update(frame : Frame) : Int32\n    #{expression}\n  end\nend\n"
      result = receiver_op_assignment_parse(source, label)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
    end
  end

  it "rejects a property OpAssign forged as the left operand of an ungrouped operator" do
    source = "class ReceiverOpAssignmentProbe\n  def update(state : State, first : Int32, second : Int32)\n    state.depth += first + second\n  end\nend\n"
    tree = receiver_op_assignment_expect_complete(source, "forged-opassign-left-operand")
    assignment = tree.nodes.find(&.kind.op_assign?).not_nil!
    assignment.name.should eq("+")
    target_ref = assignment.children.first
    target = tree.resolve(target_ref)
    rhs = tree.resolve(assignment.children.last)
    rhs.kind.call?.should be_true
    rhs.name.should eq("+")
    first_ref = rhs.children[0]
    second_ref = rhs.children[1]
    first = tree.resolve(first_ref)
    second = tree.resolve(second_ref)
    first.name.should eq("first")
    second.name.should eq("second")

    shortened_span = AdamasV2::SourceSpan.new(tree.revision, target.span.start_byte, first.span.end_byte)
    forged_nodes = tree.nodes.map do |node|
      if node.ref == rhs.ref
        AdamasV2::SyntaxNode.new(
          rhs.ref,
          AdamasV2::SyntaxNodeKind::OpAssign,
          shortened_span,
          assignment.name,
          nil,
          [target_ref, first_ref],
          nil,
          assignment.name_span
        )
      elsif node.ref == assignment.ref
        AdamasV2::SyntaxNode.new(
          assignment.ref,
          AdamasV2::SyntaxNodeKind::Call,
          assignment.span,
          "+",
          nil,
          [rhs.ref, second_ref],
          AdamasV2::CallForm::Operator,
          rhs.name_span
        )
      else
        node
      end
    end
    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, forged_nodes)
    end
    error.message.not_nil!.should eq(
      "assignment source association: receiver property compound assignment must remain the right operand of a following binary operator"
    )
  end

  it "preserves the unbound-call invalid-target guard" do
    source = "missing += )"
    result = receiver_op_assignment_parse(source, "unbound-call-target")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil

    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(result.revision)
    operator_start = source.index("+=").not_nil!.to_i64
    span.start_byte.should eq(operator_start)
    span.end_byte.should eq(operator_start + 2)
  end
end
