require "../spec_helper"
require "digest/sha256"

private IF_CONDITION_TAIL_FIXTURE_ROOT = File.join(__DIR__, "fixtures", "common_if_condition_tail")
private IF_CONDITION_TAIL_MEASURED     = [
  {"01-method-assignment-if-condition.cr", "7bbce8391128ce1c49dc499e0706ca29dd882a75a9bf7d40cb3ac01c40638184", "if", "if local = 1"},
  {"02-top-level-if-condition-assignment.cr", "8ac20db9d7f1c1cdd9413d0a5cfe285c9e6ba232c01ca2dd47703decb1c9c491", "if", "if index = 1"},
  {"03-method-assignment-unless-condition.cr", "6c5e3ffe29ee7ab47e33069d1307e2034869e0249804172d55fc5c0f6b22de72", "unless", "unless local = 1"},
  {"04-nested-if-condition-assignments.cr", "1c76be05896d48e8be449e09d07497643e92a21aa543ff5a0fac89455bf66695", "if", "if outer = if"},
  {"05-own-source-wrapped-excerpt.cr", "49aa8a8ac497f5b84f4a433cdaf5c62c648a64f9f9a94d0dec2ae8d051f1c40d", "if", "if parse_result = @parse_result"},
]
private IF_CONDITION_TAIL_METHODS = [
  {"07-proposed-method-leading-if-plus.cr", "if", "if flag"},
  {"08-proposed-method-leading-unless-plus.cr", "unless", "unless flag"},
]
private IF_CONDITION_TAIL_TRANSFER_FIXTURES = [
  {"09-proposed-transfer-in-assignment-rhs.cr", "break", "429c1fba1f27859a09ca4d58c0bd7373b5d095171b5052589cf74e2eff3d46fb"},
  {"10-proposed-transfer-in-call-argument.cr", "next", "dd891fbb5d49559a44b2885c4784d7f5b71c73e4e8b7eb92edede32fdd0ac703"},
  {"11-proposed-transfer-in-if-condition.cr", "break", "d3e91000d5c4d0480320066724e73b93d74825ad62165a5cf8e8149b490c3e7d"},
]

private def if_condition_tail_parse(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-if-condition-tail", "mem://common-if-condition-tail/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def if_condition_tail_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def if_condition_tail_control(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  kind_name : String,
  source_prefix : String,
) : AdamasV2::SyntaxNode
  kind = kind_name == "if" ? AdamasV2::SyntaxNodeKind::If : AdamasV2::SyntaxNodeKind::Unless
  tree.nodes.find do |node|
    node.kind == kind && if_condition_tail_text(revision, node.span).starts_with?(source_prefix)
  end.not_nil!
end

private def if_condition_tail_assert_control_end(
  revision : AdamasV2::SourceRevision,
  control : AdamasV2::SyntaxNode,
  label : String,
) : Nil
  ending = control.end_span.not_nil!
  if_condition_tail_text(revision, ending).should eq("end"), label
  control.span.end_byte.should eq(ending.end_byte), label
  control.children.size.should eq(3), label
end

private def if_condition_tail_assert_number(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  ref : AdamasV2::NodeRef,
  expected : String,
  label : String,
) : Nil
  node = tree.resolve(ref)
  node.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), label
  if_condition_tail_text(revision, node.span).should eq(expected), label
end

private def if_condition_tail_assert_assign(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  node : AdamasV2::SyntaxNode,
  expected_name : String,
  expected_value_source : String,
  label : String,
) : AdamasV2::SyntaxNode
  node.kind.should eq(AdamasV2::SyntaxNodeKind::Assign), label
  node.children.size.should eq(2), label
  target = tree.resolve(node.children[0])
  target.kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
  target.name.should eq(expected_name), label
  if_condition_tail_text(revision, target.span).should eq(expected_name), label
  value = tree.resolve(node.children[1])
  if_condition_tail_text(revision, value.span).should eq(expected_value_source), label
  value
end

private def if_condition_tail_assert_call_block(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  source : String,
  ref : AdamasV2::NodeRef,
  expected_call_name : String,
  expected_parameter : String,
  label : String,
) : {AdamasV2::SyntaxNode, AdamasV2::SyntaxNode, AdamasV2::SyntaxNode}
  wrapper = tree.resolve(ref)
  wrapper.kind.call_with_block?.should be_true, label
  wrapper.children.size.should eq(2), label

  call = tree.resolve(wrapper.children[0])
  call.kind.call?.should be_true, label
  call.name.should eq(expected_call_name), label

  block = tree.resolve(wrapper.children[1])
  block.kind.block?.should be_true, label
  block.block_parameters.map(&.name).should eq([expected_parameter]), label
  block.children.size.should eq(1), label
  parameter = block.block_parameters.first
  if_condition_tail_text(revision, parameter.name_span).should eq(expected_parameter), label

  block_start = source.index("do |#{expected_parameter}|").not_nil!.to_i64
  block.span.start_byte.should eq(block_start), label
  ending = block.end_span.not_nil!
  if_condition_tail_text(revision, ending).should eq("end"), label
  block.span.end_byte.should eq(ending.end_byte), label
  wrapper.span.start_byte.should eq(call.span.start_byte), label
  wrapper.span.end_byte.should eq(block.span.end_byte), label
  {wrapper, call, block}
end

describe "common If/Unless assignment conditions and expression tails" do
  IF_CONDITION_TAIL_MEASURED.each do |filename, expected_sha, kind_name, source_prefix|
    it "admits Pin-measured assignment condition syntax with exact edges: #{filename}" do
      source = File.read(File.join(IF_CONDITION_TAIL_FIXTURE_ROOT, filename))
      Digest::SHA256.hexdigest(source).should eq(expected_sha), filename
      revision, result = if_condition_tail_parse(source, filename)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      result.root.should eq(tree.root)

      control = if_condition_tail_control(tree, revision, kind_name, source_prefix)
      if_condition_tail_assert_control_end(revision, control, filename)
      condition = tree.resolve(control.children[0])

      case filename
      when "01-method-assignment-if-condition.cr"
        value = if_condition_tail_assert_assign(tree, revision, condition, "local", "1", filename)
        if_condition_tail_assert_number(tree, revision, value.ref, "1", filename)
        outer = tree.nodes.find do |node|
          node.kind.assign? && node.span.start_byte < control.span.start_byte &&
            node.span.end_byte == control.span.end_byte
        end.not_nil!
        outer.children.last.should eq(control.ref), filename
        outer_target = tree.resolve(outer.children.first)
        outer_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var), filename
        outer_target.name.should eq("x"), filename
        if_condition_tail_text(revision, outer_target.span).should eq("x"), filename
      when "02-top-level-if-condition-assignment.cr"
        tree.root.should eq(control.ref), filename
        value = if_condition_tail_assert_assign(tree, revision, condition, "index", "1", filename)
        if_condition_tail_assert_number(tree, revision, value.ref, "1", filename)
      when "03-method-assignment-unless-condition.cr"
        value = if_condition_tail_assert_assign(tree, revision, condition, "local", "1", filename)
        if_condition_tail_assert_number(tree, revision, value.ref, "1", filename)
      when "04-nested-if-condition-assignments.cr"
        nested = if_condition_tail_assert_assign(
          tree, revision, condition, "outer",
          "if inner = 1\n      inner\n    else\n      0\n    end",
          filename
        )
        nested.kind.should eq(AdamasV2::SyntaxNodeKind::If), filename
        inner_condition = tree.resolve(nested.children[0])
        inner_value = if_condition_tail_assert_assign(tree, revision, inner_condition, "inner", "1", filename)
        if_condition_tail_assert_number(tree, revision, inner_value.ref, "1", filename)
        inner_then = tree.resolve(nested.children[1])
        inner_then.kind.should eq(AdamasV2::SyntaxNodeKind::Var), filename
        inner_then.name.should eq("inner"), filename
        if_condition_tail_text(revision, inner_then.span).should eq("inner"), filename
      when "05-own-source-wrapped-excerpt.cr"
        value = if_condition_tail_assert_assign(tree, revision, condition, "parse_result", "@parse_result", filename)
        value.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable), filename
        nested_unless = tree.resolve(control.children[1])
        nested_unless.kind.should eq(AdamasV2::SyntaxNodeKind::Unless), filename
        nested_condition = tree.resolve(nested_unless.children[0])
        nested_condition.kind.should eq(AdamasV2::SyntaxNodeKind::And), filename
        nested_condition_source = if_condition_tail_text(revision, nested_condition.span)
        nested_condition_source.includes?("parse_result.class == ParseResult").should be_true, filename
        nested_condition_source.includes?("parse_result.status.complete?").should be_true, filename
        nested_condition_source.includes?("parse_result.revision.same?(@revision)").should be_true, filename
      else
        raise "unknown measured If condition fixture #{filename}"
      end
    end
  end

  IF_CONDITION_TAIL_METHODS.each do |filename, kind_name, source_prefix|
    it "proposes a method-leading #{kind_name} followed by + 1 as one expression: #{filename}" do
      source = File.read(File.join(IF_CONDITION_TAIL_FIXTURE_ROOT, filename))
      revision, result = if_condition_tail_parse(source, filename)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
      method_body = method.children.map { |ref| tree.resolve(ref) }.find(&.kind.method_body?).not_nil!
      method_body.children.size.should eq(1), filename

      control = if_condition_tail_control(tree, revision, kind_name, source_prefix)
      if_condition_tail_assert_control_end(revision, control, filename)
      plus = tree.resolve(method_body.children.first)
      plus.kind.should eq(AdamasV2::SyntaxNodeKind::Call), filename
      plus.name.should eq("+"), filename
      plus.call_form.should eq(AdamasV2::CallForm::Operator), filename
      plus.children.size.should eq(2), filename
      plus.children[0].should eq(control.ref), filename
      if_condition_tail_assert_number(tree, revision, plus.children[1], "1", filename)
      if_condition_tail_text(revision, plus.span).ends_with?("end + 1").should be_true, filename
    end
  end

  it "attaches a direct do condition to its receiver Call and keeps the outer else/end" do
    source = <<-CRYSTAL
      class IfCallBlockProbe
        def run
          if [1].any? do |item|
            item > 0
          end
            1
          else
            0
          end
        end
      end
      CRYSTAL
    revision, result = if_condition_tail_parse(source, "direct-if-condition-do")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    control = if_condition_tail_control(tree, revision, "if", "if [1].any?")
    if_condition_tail_assert_control_end(revision, control, "direct-if-condition-do")

    wrapper, call, block = if_condition_tail_assert_call_block(
      tree, revision, source, control.children[0], "any?", "item", "direct-if-condition-do"
    )
    if_condition_tail_text(revision, call.span).should eq("[1].any?"), "direct-if-condition-do"
    predicate = tree.resolve(block.children[0])
    predicate.kind.call?.should be_true
    predicate.name.should eq(">")
    predicate.call_form.should eq(AdamasV2::CallForm::Operator)
    predicate.children.size.should eq(2)
    item_read = tree.resolve(predicate.children[0])
    item_read.kind.var?.should be_true
    item_read.name.should eq("item")
    if_condition_tail_text(revision, item_read.span).should eq("item")
    if_condition_tail_assert_number(tree, revision, predicate.children[1], "0", "direct-if-condition-do")
    then_body = tree.resolve(control.children[1])
    else_body = tree.resolve(control.children[2])
    if_condition_tail_text(revision, then_body.span).should eq("1"), "direct-if-condition-do"
    if_condition_tail_text(revision, else_body.span).should eq("0"), "direct-if-condition-do"
    wrapper.span.end_byte.should be < then_body.span.start_byte
    block.end_span.not_nil!.end_byte.should be < control.end_span.not_nil!.start_byte
  end

  it "attaches an And-right do block without taking the nested or outer If ends" do
    source = <<-CRYSTAL
      class IfCallBlockProbe
        def run
          seen = false
          if ready? && [1].any? do |item|
            if item > 0
              seen = true
            else
              seen = false
            end
          end
            seen
          else
            false
          end
        end
      end
      CRYSTAL
    revision, result = if_condition_tail_parse(source, "and-right-nested-if-do")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    control = if_condition_tail_control(tree, revision, "if", "if ready? &&")
    if_condition_tail_assert_control_end(revision, control, "and-right-nested-if-do")

    condition = tree.resolve(control.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    condition.children.size.should eq(2)
    left = tree.resolve(condition.children[0])
    left.kind.call?.should be_true
    left.name.should eq("ready?")
    if_condition_tail_text(revision, left.span).should eq("ready?")
    wrapper, call, block = if_condition_tail_assert_call_block(
      tree, revision, source, condition.children[1], "any?", "item", "and-right-nested-if-do"
    )
    if_condition_tail_text(revision, call.span).should eq("[1].any?"), "and-right-nested-if-do"

    nested_if = tree.resolve(block.children[0])
    nested_if.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    nested_if.children.size.should eq(3)
    if_condition_tail_text(revision, nested_if.end_span.not_nil!).should eq("end")
    nested_if.end_span.not_nil!.end_byte.should be < block.end_span.not_nil!.start_byte
    nested_condition = tree.resolve(nested_if.children[0])
    nested_condition.kind.call?.should be_true
    nested_condition.name.should eq(">")
    nested_condition.call_form.should eq(AdamasV2::CallForm::Operator)
    nested_condition.children.size.should eq(2)
    nested_item_read = tree.resolve(nested_condition.children[0])
    nested_item_read.kind.var?.should be_true
    nested_item_read.name.should eq("item")
    if_condition_tail_text(revision, nested_item_read.span).should eq("item")
    if_condition_tail_assert_number(tree, revision, nested_condition.children[1], "0", "nested-if-condition")
    if_condition_tail_text(revision, nested_condition.span).should eq("item > 0")
    then_assignment = tree.resolve(nested_if.children[1])
    else_assignment = tree.resolve(nested_if.children[2])
    if_condition_tail_assert_assign(tree, revision, then_assignment, "seen", "true", "nested-if-then")
    if_condition_tail_assert_assign(tree, revision, else_assignment, "seen", "false", "nested-if-else")

    then_body = tree.resolve(control.children[1])
    else_body = tree.resolve(control.children[2])
    then_body.kind.var?.should be_true
    then_body.name.should eq("seen")
    if_condition_tail_text(revision, then_body.span).should eq("seen")
    if_condition_tail_text(revision, else_body.span).should eq("false")
    wrapper.span.end_byte.should be < then_body.span.start_byte
    block.end_span.not_nil!.end_byte.should be < control.end_span.not_nil!.start_byte
  end

  it "attaches an Or-right do block under Unless with its own end before the else arm" do
    source = <<-CRYSTAL
      class IfCallBlockProbe
        def run
          unless false || [1].any? do |item|
            item > 0
          end
            1
          else
            0
          end
        end
      end
      CRYSTAL
    revision, result = if_condition_tail_parse(source, "unless-or-right-condition-do")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    control = if_condition_tail_control(tree, revision, "unless", "unless false ||")
    if_condition_tail_assert_control_end(revision, control, "unless-or-right-condition-do")

    condition = tree.resolve(control.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Or)
    condition.children.size.should eq(2)
    if_condition_tail_text(revision, tree.resolve(condition.children[0]).span).should eq("false")
    wrapper, call, block = if_condition_tail_assert_call_block(
      tree, revision, source, condition.children[1], "any?", "item", "unless-or-right-condition-do"
    )
    if_condition_tail_text(revision, call.span).should eq("[1].any?"), "unless-or-right-condition-do"
    if_condition_tail_text(revision, tree.resolve(block.children[0]).span).should eq("item > 0")
    if_condition_tail_text(revision, tree.resolve(control.children[1]).span).should eq("1")
    if_condition_tail_text(revision, tree.resolve(control.children[2]).span).should eq("0")
    wrapper.span.end_byte.should be < tree.resolve(control.children[1]).span.start_byte
    block.end_span.not_nil!.end_byte.should be < control.end_span.not_nil!.start_byte
  end

  it "preserves a local assignment at the head of a do-block condition" do
    source = <<-CRYSTAL
      class IfCallBlockProbe
        def run
          if matched = [1].any? do |item|
            item > 0
          end
            matched
          else
            false
          end
        end
      end
      CRYSTAL
    revision, result = if_condition_tail_parse(source, "assignment-head-condition-do")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    control = if_condition_tail_control(tree, revision, "if", "if matched =")
    if_condition_tail_assert_control_end(revision, control, "assignment-head-condition-do")

    condition = tree.resolve(control.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target = tree.resolve(condition.children[0])
    target.kind.var?.should be_true
    target.name.should eq("matched")
    if_condition_tail_text(revision, target.span).should eq("matched")
    wrapper, call, block = if_condition_tail_assert_call_block(
      tree, revision, source, condition.children[1], "any?", "item", "assignment-head-condition-do"
    )
    if_condition_tail_text(revision, call.span).should eq("[1].any?"), "assignment-head-condition-do"
    if_condition_tail_text(revision, tree.resolve(block.children[0]).span).should eq("item > 0")
    then_body = tree.resolve(control.children[1])
    then_body.kind.var?.should be_true
    then_body.name.should eq("matched")
    if_condition_tail_text(revision, then_body.span).should eq("matched")
    if_condition_tail_text(revision, tree.resolve(control.children[2]).span).should eq("false")
    wrapper.span.end_byte.should be < then_body.span.start_byte
  end

  it "keeps a receiverless brace call block on the assignment RHS at an If condition head" do
    source = <<-CRYSTAL
      class IfCallBlockProbe
        def run
          @receiver.work() do
            if selected = receiverless_call(1) { |item| item }
              selected
            end
          end
        end
      end
      CRYSTAL
    revision, result = if_condition_tail_parse(source, "assignment-head-condition-brace-in-call-block")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    control = if_condition_tail_control(tree, revision, "if", "if selected =")
    if_condition_tail_assert_control_end(revision, control, "assignment-head-condition-brace-in-call-block")

    outer = tree.nodes.find do |node|
      node.kind.call_with_block? && tree.resolve(node.children.first).name == "work"
    end.not_nil!
    outer_block = tree.resolve(outer.children.last)
    outer_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    outer_block.children.should contain(control.ref)

    condition = tree.resolve(control.children.first)
    wrapper = if_condition_tail_assert_assign(
      tree, revision, condition, "selected", "receiverless_call(1) { |item| item }",
      "assignment-head-condition-brace-in-call-block"
    )
    wrapper.kind.call_with_block?.should be_true
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    call.name.should eq("receiverless_call")
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.size.should eq(1)
    if_condition_tail_assert_number(tree, revision, call.children.first, "1", "assignment-head-condition-brace-in-call-block")

    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    block.block_parameters.map(&.name).should eq(["item"])
    block.children.size.should eq(1)
    item_read = tree.resolve(block.children.first)
    item_read.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    item_read.name.should eq("item")
    parameter = block.block_parameters.first
    if_condition_tail_text(revision, parameter.name_span).should eq("item")
    if_condition_tail_text(revision, block.header_span.not_nil!).should eq("|item|")
    if_condition_tail_text(revision, block.end_span.not_nil!).should eq("}")
    if_condition_tail_text(revision, block.span).should eq("{ |item| item }")
    wrapper.span.start_byte.should eq(call.span.start_byte)
    wrapper.span.end_byte.should eq(block.span.end_byte)

    then_body = tree.resolve(control.children[1])
    then_body.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    then_body.name.should eq("selected")
    if_condition_tail_text(revision, then_body.span).should eq("selected")
    if_condition_tail_text(revision, control.end_span.not_nil!).should eq("end")
    if_condition_tail_text(revision, outer_block.end_span.not_nil!).should eq("end")
    block.span.end_byte.should be < then_body.span.start_byte
    control.end_span.not_nil!.end_byte.should be < outer_block.end_span.not_nil!.start_byte
  end

  it "keeps a braced CallWithBlock condition as a working delimiter control" do
    source = <<-CRYSTAL
      class IfCallBlockProbe
        def run
          if ready? && [1].any? { |item| item > 0 }
            1
          else
            0
          end
        end
      end
      CRYSTAL
    revision, result = if_condition_tail_parse(source, "and-right-condition-brace")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = if_condition_tail_control(tree, revision, "if", "if ready? &&")
    condition = tree.resolve(control.children[0])
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::And)
    condition.children.size.should eq(2)
    wrapper = tree.resolve(condition.children[1])
    wrapper.kind.call_with_block?.should be_true
    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["item"])
    if_condition_tail_text(revision, block.end_span.not_nil!).should eq("}")
    if_condition_tail_text(revision, tree.resolve(control.children[1]).span).should eq("1")
    if_condition_tail_text(revision, tree.resolve(control.children[2]).span).should eq("0")
  end

  it "keeps the admitted direct While-body If transfer pair as the positive owner control" do
    source = File.read(File.join(__DIR__, "fixtures", "common_if", "13-method-loop-transfer-under-if.cr"))
    Digest::SHA256.hexdigest(source).should eq("aa5e3f5ecfb8faf29ca4eb245406b03c98c72897162bcfd893d33b16e3c09edf")
    revision, result = if_condition_tail_parse(source, "direct-if-transfer-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    while_node = tree.nodes.find(&.kind.while?).not_nil!
    while_node.children.size.should eq(2)
    body = tree.resolve(while_node.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    body.children.size.should eq(3)
    condition = tree.resolve(body.children[0])
    if_condition_tail_text(revision, condition.span).should eq("flag")
    tree.resolve(body.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    tree.resolve(body.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Next)
  end

  IF_CONDITION_TAIL_TRANSFER_FIXTURES.each do |filename, transfer, expected_sha|
    it "admits Pin-measured nested If transfer syntax with exact parent slots: #{filename}" do
      source = File.read(File.join(IF_CONDITION_TAIL_FIXTURE_ROOT, filename))
      Digest::SHA256.hexdigest(source).should eq(expected_sha), filename
      revision, result = if_condition_tail_parse(source, filename)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      result.root.should eq(tree.root)

      kind = transfer == "break" ? AdamasV2::SyntaxNodeKind::Break : AdamasV2::SyntaxNodeKind::Next
      transfer_node = tree.nodes.find { |node| node.kind == kind }.not_nil!
      transfer_node.children.should be_empty
      expected_start = source.index(transfer).not_nil!.to_i64
      transfer_node.span.start_byte.should eq(expected_start), filename
      transfer_node.span.end_byte.should eq(expected_start + transfer.bytesize), filename
      if_condition_tail_text(revision, transfer_node.span).should eq(transfer), filename
      tree.resolve(transfer_node.ref).ref.should eq(transfer_node.ref), filename

      control = if_condition_tail_control(tree, revision, "if", "if flag")
      if_condition_tail_assert_control_end(revision, control, filename)
      tree.resolve(control.ref).ref.should eq(control.ref), filename
      condition = tree.resolve(control.children[0])
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var), filename
      condition.name.should eq("flag"), filename
      if_condition_tail_text(revision, condition.span).should eq("flag"), filename
      branch_transfer = tree.resolve(control.children[1])
      branch_transfer.ref.should eq(transfer_node.ref), filename
      else_value = tree.resolve(control.children[2])
      expected_else = filename == "11-proposed-transfer-in-if-condition.cr" ? "true" : "0"
      if_condition_tail_text(revision, else_value.span).should eq(expected_else), filename

      case filename
      when "09-proposed-transfer-in-assignment-rhs.cr"
        assignment = tree.nodes.find do |node|
          node.kind.assign? && node.children.size == 2 && node.children.last == control.ref
        end.not_nil!
        target = tree.resolve(assignment.children.first)
        target.kind.should eq(AdamasV2::SyntaxNodeKind::Var), filename
        target.name.should eq("value"), filename
        if_condition_tail_text(revision, target.span).should eq("value"), filename
        if_condition_tail_text(revision, assignment.span).should eq("value = #{if_condition_tail_text(revision, control.span)}"), filename
        assignment.span.end_byte.should eq(control.span.end_byte), filename
        tree.resolve(assignment.ref).ref.should eq(assignment.ref), filename
        while_node = tree.nodes.find do |node|
          node.kind.while? && tree.resolve(node.children.last).children.first == assignment.ref
        end.not_nil!
        while_body = tree.resolve(while_node.children.last)
        while_body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions), filename
        while_body.children.first.should eq(assignment.ref), filename
        tree.resolve(while_body.children.first).ref.should eq(assignment.ref), filename
      when "10-proposed-transfer-in-call-argument.cr"
        call = tree.nodes.find do |node|
          node.kind.call? && node.name == "consume" && node.children == [control.ref]
        end.not_nil!
        call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect), filename
        if_condition_tail_text(revision, call.name_span.not_nil!).should eq("consume"), filename
        if_condition_tail_text(revision, call.span).should eq("consume(#{if_condition_tail_text(revision, control.span)})"), filename
        while_node = tree.nodes.find { |node| node.kind.while? && node.children.last == call.ref }.not_nil!
        tree.resolve(while_node.children.last).ref.should eq(call.ref), filename
      when "11-proposed-transfer-in-if-condition.cr"
        while_node = tree.nodes.find { |node| node.kind.while? && node.children.first == control.ref }.not_nil!
        while_node.children.size.should eq(2), filename
        tree.resolve(while_node.children.first).ref.should eq(control.ref), filename
        while_body = tree.resolve(while_node.children.last)
        while_body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), filename
        if_condition_tail_text(revision, while_body.span).should eq("0"), filename
      else
        raise "unknown Pin-measured transfer fixture #{filename}"
      end
    end
  end
end
