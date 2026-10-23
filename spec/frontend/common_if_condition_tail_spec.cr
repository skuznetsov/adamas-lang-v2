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
