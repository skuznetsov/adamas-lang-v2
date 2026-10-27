require "../spec_helper"

private def receiver_property_assignment_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-property-assignment", "mem://receiver-property-assignment/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_property_assignment_expect_complete(source : String, label : String) : AdamasV2::SyntaxTree
  result = receiver_property_assignment_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.should_not be_nil
  result.root.should_not be_nil

  tree = result.tree.not_nil!
  writes = tree.nodes.select do |node|
    node.kind.call? && node.call_form == AdamasV2::CallForm::PropertyWrite
  end
  writes.size.should eq(1), label
  receiver_property_assignment_validate_writes(tree, writes, label)
  tree
end

private def receiver_property_assignment_validate_writes(
  tree : AdamasV2::SyntaxTree,
  writes : Array(AdamasV2::SyntaxNode),
  label : String,
) : Nil
  writes.each do |write|
    write.children.size.should eq(2)
    write.name.not_nil!.ends_with?("=").should be_true
    receiver = tree.resolve(write.children[0])
    value = tree.resolve(write.children[1])
    write.span.start_byte.should eq(receiver.span.start_byte)
    write.span.end_byte.should eq(value.span.end_byte)
    selector = write.name_span.not_nil!
    source_selector = String.new(tree.revision.bytes[selector.start_byte.to_i...selector.end_byte.to_i])
    write.name.not_nil!.should eq("#{source_selector}=")
    tree.nodes.none? do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Receiver &&
        node.name_span.try(&.start_byte) == selector.start_byte &&
        node.name_span.try(&.end_byte) == selector.end_byte
    end.should be_true, "#{label}: property setter left an orphan getter"
  end
end

private def receiver_property_assignment_text(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : String
  String.new(tree.revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

describe "source-owned receiver property assignment" do
  it "admits the minimal receiver setter at the current parser barrier" do
    source = "class Probe\n  def run(state)\n    state.contains_case = true\n  end\nend\n"
    receiver_property_assignment_expect_complete(source, "minimal")
  end

  it "admits a setter after a receiver chain" do
    source = "class Probe\n  def run(waiter, value)\n    waiter.value.cv_mu = value\n  end\nend\n"
    receiver_property_assignment_expect_complete(source, "chained-receiver")
  end

  it "admits an indexed expression as the receiver" do
    source = "class Probe\n  def run(items, index, value)\n    items[index].value = value\n  end\nend\n"
    receiver_property_assignment_expect_complete(source, "indexed-receiver")
  end

  it "admits a call result as the receiver" do
    source = "class Probe\n  def run(value)\n    build().value = value\n  end\nend\n"
    receiver_property_assignment_expect_complete(source, "call-receiver")
  end

  it "preserves receiver command arguments while checking for a setter" do
    source = "class Probe\n  def run(state, value)\n    state.consume value\n  end\nend\n"
    result = receiver_property_assignment_parse(source, "receiver-command-call")
    detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    result.status.should eq(AdamasV2::ParseStatus::Complete), detail
    tree = result.tree.not_nil!
    calls = tree.nodes.select do |node|
      node.kind.call? && node.name == "consume" && node.call_form == AdamasV2::CallForm::ReceiverCommandArguments
    end
    calls.size.should eq(1)
    calls.first.children.size.should eq(2)
    tree.nodes.none? { |node| node.call_form == AdamasV2::CallForm::PropertyWrite }.should be_true
  end

  it "admits a grouped expression as the receiver" do
    source = "class Probe\n  def run(state, value)\n    (state).value = value\n  end\nend\n"
    receiver_property_assignment_expect_complete(source, "grouped-receiver")
  end

  it "keeps a property setter composable on the shared assignment RHS" do
    source = "class Probe\n  def run(state, value)\n    saved = state.value = value\n    saved\n  end\nend\n"
    receiver_property_assignment_expect_complete(source, "nested-assignment-rhs")
  end

  it "recognizes a setter before surrounding operators and keeps its full RHS" do
    source = "class Probe\n  def run(a, state, b, c)\n    a + state.value = b + c\n  end\nend\n"
    tree = receiver_property_assignment_expect_complete(source, "operator-precedence")
    outer = tree.nodes.find do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == "+" &&
        receiver_property_assignment_text(tree, node) == "a + state.value = b + c"
    end.not_nil!
    outer.children.size.should eq(2)
    tree.resolve(outer.children[0]).name.should eq("a")
    write = tree.resolve(outer.children[1])
    write.call_form.should eq(AdamasV2::CallForm::PropertyWrite)
    rhs = tree.resolve(write.children[1])
    rhs.kind.call?.should be_true
    rhs.call_form.should eq(AdamasV2::CallForm::Operator)
    rhs.name.should eq("+")
    receiver_property_assignment_text(tree, rhs).should eq("b + c")
    tree.resolve(rhs.children[0]).name.should eq("b")
    tree.resolve(rhs.children[1]).name.should eq("c")
  end

  it "supports the setter on a boolean operator right operand" do
    source = "class Probe\n  def run(a, state, b)\n    a || state.value = b\n  end\nend\n"
    tree = receiver_property_assignment_expect_complete(source, "boolean-operator-precedence")
    outer = tree.nodes.find do |node|
      node.kind.or? && receiver_property_assignment_text(tree, node) == "a || state.value = b"
    end.not_nil!
    outer.children.size.should eq(2)
    tree.resolve(outer.children[0]).name.should eq("a")
    tree.resolve(outer.children[1]).call_form.should eq(AdamasV2::CallForm::PropertyWrite)
  end

  it "rejects an adjacent question-suffix assignment spelling" do
    source = "class Probe\n  def run(state, value)\n    state.value?=value\n  end\nend\n"
    result = receiver_property_assignment_parse(source, "adjacent-question-suffix-assignment")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
    result.root.should be_nil
    result.tree.should be_nil
  end

  it "right-associates chained property setters without publishing getter calls" do
    source = "class Probe\n  def run(state, other, value)\n    saved = state.value = other.value = value\n    saved\n  end\nend\n"
    result = receiver_property_assignment_parse(source, "nested-property-setters")
    detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    result.status.should eq(AdamasV2::ParseStatus::Complete), detail
    tree = result.tree.not_nil!
    writes = tree.nodes.select { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::PropertyWrite }
    writes.size.should eq(2)
    receiver_property_assignment_validate_writes(tree, writes, "nested-property-setters")
    outer = writes.find { |node| receiver_property_assignment_text(tree, node) == "state.value = other.value = value" }.not_nil!
    inner = writes.find { |node| receiver_property_assignment_text(tree, node) == "other.value = value" }.not_nil!
    tree.resolve(outer.children[1]).ref.should eq(inner.ref)
    assignment = tree.nodes.find do |node|
      node.kind.assign? && receiver_property_assignment_text(tree, node) == "saved = state.value = other.value = value"
    end.not_nil!
    tree.resolve(assignment.children[1]).ref.should eq(outer.ref)
  end

  it "preserves suffix selectors and keeps adjacent inequality as an operator" do
    suffix_tree = receiver_property_assignment_expect_complete(
      "class Probe\n  def run(state, value)\n    state.value? = value\n  end\nend\n",
      "question-suffix-selector"
    )
    suffix_write = suffix_tree.nodes.find { |node| node.call_form == AdamasV2::CallForm::PropertyWrite }.not_nil!
    suffix_write.name.should eq("value?=")

    bang_tree = receiver_property_assignment_expect_complete(
      "class Probe\n  def run(state, value)\n    state.value! = value\n  end\nend\n",
      "bang-suffix-selector"
    )
    bang_write = bang_tree.nodes.find { |node| node.call_form == AdamasV2::CallForm::PropertyWrite }.not_nil!
    bang_write.name.should eq("value!=")

    source = "class Probe\n  def run(state, value)\n    state.value!=value\n  end\nend\n"
    inequality = receiver_property_assignment_parse(source, "adjacent-inequality")
    inequality.status.should eq(AdamasV2::ParseStatus::Complete), inequality.issue.try(&.message)
    tree = inequality.tree.not_nil!
    tree.nodes.any? { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == "!=" }.should be_true
    tree.nodes.none? { |node| node.call_form == AdamasV2::CallForm::PropertyWrite }.should be_true
  end

  it "rejects a line break before the property assignment operator" do
    source = "class Probe\n  def run(state, value)\n    state.value\n      = value\n  end\nend\n"
    result = receiver_property_assignment_parse(source, "newline-before-equals")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
    result.root.should be_nil
    result.tree.should be_nil
  end

  it "attaches a do block to the shared property RHS expression" do
    source = <<-CRYSTAL
      class Probe
        def run(state)
          state.value = build do |item|
            item
          end
        end
      end
      CRYSTAL
    tree = receiver_property_assignment_expect_complete(source, "do-block-rhs")
    write = tree.nodes.find { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::PropertyWrite }.not_nil!
    value = tree.resolve(write.children[1])
    value.kind.call_with_block?.should be_true
    value.children.size.should eq(2)
    call = tree.resolve(value.children[0])
    call.kind.call?.should be_true
    call.name.should eq("build")
    block = tree.resolve(value.children[1])
    block.kind.block?.should be_true
    block.children.size.should eq(1)
    block.block_parameters.map(&.name).should eq(["item"])
    body = tree.resolve(block.children.first)
    body.kind.var?.should be_true
    body.name.should eq("item")
  end

  it "attaches a brace block to the shared property RHS expression" do
    source = <<-CRYSTAL
      class Probe
        def run(state)
          state.value = build { 7 }
        end
      end
      CRYSTAL
    tree = receiver_property_assignment_expect_complete(source, "brace-block-rhs")
    write = tree.nodes.find { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::PropertyWrite }.not_nil!
    value = tree.resolve(write.children[1])
    value.kind.call_with_block?.should be_true
    value.children.size.should eq(2)
    call = tree.resolve(value.children[0])
    call.name.should eq("build")
    block = tree.resolve(value.children[1])
    block.kind.block?.should be_true
    block.children.size.should eq(1)
    body = tree.resolve(block.children.first)
    body.kind.number_literal?.should be_true
    String.new(tree.revision.bytes[body.span.start_byte.to_i...body.span.end_byte.to_i]).should eq("7")
  end

  it "admits a zero-parameter proc literal as a property RHS and preserves the next statement" do
    source = <<-CRYSTAL
      class Probe
        def run(state)
          state.callback = -> { 1 }
          after = 2
        end
      end
      CRYSTAL
    tree = receiver_property_assignment_expect_complete(source, "brace-proc-literal-rhs")
    write = tree.nodes.find { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::PropertyWrite }.not_nil!
    value = tree.resolve(write.children[1])
    value.kind.to_s.should eq("ProcLiteral")
    receiver_property_assignment_text(tree, value).should eq("-> { 1 }")
    receiver_property_assignment_text(tree, write).should eq("state.callback = -> { 1 }")

    after = tree.nodes.find do |node|
      node.kind.assign? && receiver_property_assignment_text(tree, node) == "after = 2"
    end.not_nil!
    after.span.start_byte.should be > write.span.end_byte
  end

  it "admits a typed do/end proc literal as a property RHS and preserves the next statement" do
    source = <<-CRYSTAL
      class Probe
        def run(state)
          state.callback = ->(item : Int32) do
            item
          end
          after = 2
        end
      end
      CRYSTAL
    proc_start = source.byte_index("->").not_nil!
    after_start = source.byte_index("\n    after = 2").not_nil!
    expected_value = String.new(source.to_slice[proc_start...after_start])

    tree = receiver_property_assignment_expect_complete(source, "typed-do-proc-literal-rhs")
    write = tree.nodes.find { |node| node.kind.call? && node.call_form == AdamasV2::CallForm::PropertyWrite }.not_nil!
    value = tree.resolve(write.children[1])
    value.kind.to_s.should eq("ProcLiteral")
    value.span.start_byte.should eq(proc_start)
    value.span.end_byte.should eq(after_start)
    receiver_property_assignment_text(tree, value).should eq(expected_value)
    receiver_property_assignment_text(tree, write).should eq("state.callback = #{expected_value}")

    after = tree.nodes.find do |node|
      node.kind.assign? && receiver_property_assignment_text(tree, node) == "after = 2"
    end.not_nil!
    after.span.start_byte.should be > write.span.end_byte
  end

  it "admits the same proc literal category as an index-write RHS" do
    source = <<-CRYSTAL
      class Probe
        def run(items, index)
          items[index] = -> { 1 }
          after = 2
        end
      end
      CRYSTAL
    result = receiver_property_assignment_parse(source, "index-write-proc-literal-rhs")
    detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    result.status.should eq(AdamasV2::ParseStatus::Complete), detail
    tree = result.tree.not_nil!
    writes = tree.nodes.select do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::IndexWrite
    end
    writes.size.should eq(1)
    write = writes.first
    write.children.size.should eq(3)
    value = tree.resolve(write.children[2])
    value.kind.to_s.should eq("ProcLiteral")
    receiver_property_assignment_text(tree, value).should eq("-> { 1 }")
    receiver_property_assignment_text(tree, write).should eq("items[index] = -> { 1 }")

    after = tree.nodes.find do |node|
      node.kind.assign? && receiver_property_assignment_text(tree, node) == "after = 2"
    end.not_nil!
    after.span.start_byte.should be > write.span.end_byte
  end

  it "keeps a trailing postfix if outside the property write and its block RHS" do
    source = <<-CRYSTAL
      class Probe
        def run(state, ready)
          state.value = build do
            7
          end if ready
        end
      end
      CRYSTAL
    tree = receiver_property_assignment_expect_complete(source, "do-block-rhs-postfix-if")
    control = tree.nodes.find(&.kind.if?).not_nil!
    control.children.size.should eq(3)
    condition = tree.resolve(control.children[0])
    condition.kind.var?.should be_true
    condition.name.should eq("ready")
    write = tree.resolve(control.children[1])
    write.kind.call?.should be_true
    write.call_form.should eq(AdamasV2::CallForm::PropertyWrite)
    value = tree.resolve(write.children[1])
    value.kind.call_with_block?.should be_true
    tree.resolve(value.children[1]).kind.block?.should be_true
  end
end
