require "../spec_helper"

private def nominal_plain_assignment_rhs_result(source : String)
  unit = AdamasV2::SourceUnitKey.new(
    "nominal-plain-assignment-rhs-spec",
    "mem://nominal-plain-assignment-rhs",
    "root"
  )
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision).parse
end

private def nominal_plain_assignment_rhs_text(span : AdamasV2::SourceSpan, revision : AdamasV2::SourceRevision) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

describe "shared nominal plain-assignment RHS grammar" do
  it "parses arrays and nested calls for local and instance-variable targets" do
    {
      {"class Holder\n  @value = [1] of Int32\nend\n", "@value", AdamasV2::SyntaxNodeKind::InstanceVariable, "[1] of Int32", AdamasV2::SyntaxNodeKind::ArrayLiteral},
      {"class Holder\n  values = [1]\nend\n", "values", AdamasV2::SyntaxNodeKind::Var, "[1]", AdamasV2::SyntaxNodeKind::NonemptyArrayLiteral},
      {"class Holder\n  @value = build([1] of Int32)\nend\n", "@value", AdamasV2::SyntaxNodeKind::InstanceVariable, "build([1] of Int32)", AdamasV2::SyntaxNodeKind::Call},
    }.each do |source, target_name, target_kind, value_text, value_kind|
      result = nominal_plain_assignment_rhs_result(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil

      tree = result.tree.not_nil!
      assignment = tree.nodes.find(&.kind.assign?).not_nil!
      assignment.children.size.should eq(2)
      target = tree.resolve(assignment.children.first)
      target.kind.should eq(target_kind)
      target.name.should eq(target_name)
      value = tree.resolve(assignment.children.last)
      value.kind.should eq(value_kind)
      nominal_plain_assignment_rhs_text(value.span, tree.revision).should eq(value_text)
      nominal_plain_assignment_rhs_text(assignment.span, tree.revision).should eq("#{target_name} = #{value_text}")
      assignment.span.validate_for!(tree.revision)
      tree.nodes.find(&.kind.nominal_body?).not_nil!.children.should contain(assignment.ref)
    end
  end

  it "preserves source-owned Proc and attached-block subtrees in assigned receiver RHSs" do
    named_proc_source = "module NamedProcAssignment\n  receiver = obtain_receiver()\n  result = receiver.build(callback: ->(item : Int32) { item })\nend\n"
    named_proc = nominal_plain_assignment_rhs_result(named_proc_source)
    named_proc.status.should eq(AdamasV2::ParseStatus::Complete), named_proc.issue.try(&.message)
    named_proc.issue.should be_nil
    named_tree = named_proc.tree.not_nil!
    named_assignment = named_tree.nodes.find do |node|
      node.kind.assign? && nominal_plain_assignment_rhs_text(node.span, named_tree.revision).starts_with?("result =")
    end.not_nil!
    nominal_plain_assignment_rhs_text(named_assignment.span, named_tree.revision).should eq(
      "result = receiver.build(callback: ->(item : Int32) { item })"
    )
    named_target = named_tree.resolve(named_assignment.children.first)
    named_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    named_target.name.should eq("result")
    named_value = named_tree.resolve(named_assignment.children.last)
    named_value.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    named_value.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    nominal_plain_assignment_rhs_text(named_value.span, named_tree.revision).should eq(
      "receiver.build(callback: ->(item : Int32) { item })"
    )
    named_receiver = named_tree.resolve(named_value.children.first)
    named_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    named_receiver.name.should eq("receiver")
    nominal_plain_assignment_rhs_text(named_receiver.span, named_tree.revision).should eq("receiver")
    named_argument = named_value.children.map { |ref| named_tree.resolve(ref) }
      .find { |node| node.kind.named_argument? && node.name == "callback" }.not_nil!
    named_argument.name_span.not_nil!.validate_for!(named_tree.revision)
    nominal_plain_assignment_rhs_text(named_argument.span, named_tree.revision).should eq(
      "callback: ->(item : Int32) { item }"
    )
    named_proc_node = named_tree.resolve(named_argument.children.first)
    named_proc_node.kind.should eq(AdamasV2::SyntaxNodeKind::ProcLiteral)
    nominal_plain_assignment_rhs_text(named_proc_node.span, named_tree.revision).should eq("->(item : Int32) { item }")
    named_proc_node.children.size.should eq(3)
    parameter = named_tree.resolve(named_proc_node.children[1])
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::ProcLiteralParameter)
    parameter.name.should eq("item")
    parameter.name_span.not_nil!.validate_for!(named_tree.revision)
    nominal_plain_assignment_rhs_text(parameter.name_span.not_nil!, named_tree.revision).should eq("item")
    proc_body = named_tree.resolve(named_proc_node.children[2])
    proc_body.kind.should eq(AdamasV2::SyntaxNodeKind::ProcLiteralBody)
    nominal_plain_assignment_rhs_text(proc_body.span, named_tree.revision).should eq("{ item }")
    proc_body_value = named_tree.resolve(proc_body.children.first)
    proc_body_value.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    nominal_plain_assignment_rhs_text(proc_body_value.span, named_tree.revision).should eq("item")
    named_tree.nodes.select { |node| node.children.includes?(named_proc_node.ref) }.map(&.ref).should eq([named_argument.ref])
    named_tree.named_call_argument_member?(named_argument.ref).should be_true

    block_source = "module AttachedBlockAssignment\n  receiver = obtain_receiver()\n  result = receiver.build() { 1 }\nend\n"
    attached_block = nominal_plain_assignment_rhs_result(block_source)
    attached_block.status.should eq(AdamasV2::ParseStatus::Complete), attached_block.issue.try(&.message)
    attached_block.issue.should be_nil
    block_tree = attached_block.tree.not_nil!
    block_assignment = block_tree.nodes.find do |node|
      node.kind.assign? && nominal_plain_assignment_rhs_text(node.span, block_tree.revision).starts_with?("result =")
    end.not_nil!
    nominal_plain_assignment_rhs_text(block_assignment.span, block_tree.revision).should eq("result = receiver.build() { 1 }")
    block_target = block_tree.resolve(block_assignment.children.first)
    block_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    block_target.name.should eq("result")
    block_value = block_tree.resolve(block_assignment.children.last)
    block_value.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    nominal_plain_assignment_rhs_text(block_value.span, block_tree.revision).should eq("receiver.build() { 1 }")
    block_value.children.size.should eq(2)
    block_call = block_tree.resolve(block_value.children.first)
    block_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    block_call.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
    block_receiver = block_tree.resolve(block_call.children.first)
    block_receiver.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    block_receiver.name.should eq("receiver")
    nominal_plain_assignment_rhs_text(block_receiver.span, block_tree.revision).should eq("receiver")
    block = block_tree.resolve(block_value.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    nominal_plain_assignment_rhs_text(block.span, block_tree.revision).should eq("{ 1 }")
    block.children.size.should eq(1)
    block_body = block_tree.resolve(block.children.first)
    block_body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    nominal_plain_assignment_rhs_text(block_body.span, block_tree.revision).should eq("1")
  end

  it "ends each RHS before a real adjacent-statement separator" do
    source = "class Holder\n  @value = [1] of Int32; tail = 2\nend\n"
    result = nominal_plain_assignment_rhs_result(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    body = tree.nodes.find(&.kind.nominal_body?).not_nil!
    body.children.size.should eq(2)
    assignment = tree.resolve(body.children.first)
    following = tree.resolve(body.children.last)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    following.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    nominal_plain_assignment_rhs_text(assignment.span, tree.revision).should eq("@value = [1] of Int32")
    nominal_plain_assignment_rhs_text(following.span, tree.revision).should eq("tail = 2")
    assignment.span.end_byte.should eq(source.index(';').not_nil!.to_i64)
  end

  it "keeps array expressions outside assignment RHSs under the nominal statement profile" do
    result = nominal_plain_assignment_rhs_result("class Holder\n  [1] of Int32\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "rejects malformed or unseparated trailing RHS input" do
    {
      "class Holder\n  @value = [1 of Int32\nend\n",
      "class Holder\n  @value = [1] of Int32 trailing_junk\nend\n",
      "class Holder\n  @value = [1] of Int32 (\nend\n",
      "class Holder\n  @value =\nend\n",
    }.each do |source|
      result = nominal_plain_assignment_rhs_result(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), source
      result.tree.should be_nil, source
      result.issue.should_not be_nil, source
    end
  end
end
