require "../spec_helper"

private def common_assignment_probe_parse(case_id : String) : AdamasV2::ParseResult
  source = File.read(File.join(__DIR__, "fixtures", "common_assignment", "#{case_id}.cr"))
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-assignment-corrected-red", "mem://common-assignment-corrected-red/#{case_id}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_assignment_probe_complete!(case_id : String) : AdamasV2::ParseResult
  result = common_assignment_probe_parse(case_id)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{case_id}: #{detail}"
  result.issue.should be_nil
  result.root.should_not be_nil
  result.tree.should_not be_nil
  result
end

private def common_assignment_probe_rejected!(case_id : String) : AdamasV2::ParseResult
  result = common_assignment_probe_parse(case_id)
  result.status.should eq(AdamasV2::ParseStatus::Rejected), case_id
  result.issue.should_not be_nil
  result.root.should be_nil
  result.tree.should be_nil
  result
end

private def common_assignment_probe_unsupported!(case_id : String) : AdamasV2::ParseResult
  result = common_assignment_probe_parse(case_id)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), case_id
  result.issue.should_not be_nil
  result.root.should be_nil
  result.tree.should be_nil
  result
end

private def common_assignment_probe_text(result : AdamasV2::ParseResult, node : AdamasV2::SyntaxNode) : String
  span = node.span
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def common_assignment_probe_writes(result : AdamasV2::ParseResult) : Array(AdamasV2::SyntaxNode)
  result.tree.not_nil!.nodes.select do |node|
    node.kind.call? && node.call_form.try(&.index_write?) == true
  end
end

private def common_assignment_probe_write!(
  result : AdamasV2::ParseResult,
  expression : String,
  receiver_text : String,
  index_text : String,
  value_text : String,
  expected_count : Int32 = 1,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  writes = common_assignment_probe_writes(result)
  writes.size.should eq(expected_count)
  write = writes.find { |node| common_assignment_probe_text(result, node) == expression }.not_nil!
  write.name.should eq("[]=")
  write.children.size.should eq(3)
  children = write.children.map { |child| tree.resolve(child) }
  [receiver_text, index_text, value_text].each_with_index do |expected, i|
    common_assignment_probe_text(result, children[i]).should eq(expected)
  end
  common_assignment_probe_text(result, write).should eq(expression)
  name_span = write.name_span.not_nil!
  name_span.validate_for!(result.revision)
  name_span.start_byte.should eq(name_span.end_byte)
  opening = result.revision.bytes.index('['.ord.to_u8, write.span.start_byte.to_i).not_nil!.to_i64
  (opening < write.span.end_byte).should be_true
  name_span.start_byte.should eq(opening)
  write
end

private def common_assignment_probe_assignments(result : AdamasV2::ParseResult) : Array(AdamasV2::SyntaxNode)
  result.tree.not_nil!.nodes.select(&.kind.assign?)
end

private def common_assignment_probe_assignment!(
  result : AdamasV2::ParseResult,
  expression : String,
  target_text : String,
  value_text : String,
  expected_count : Int32 = 1,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  assignments = common_assignment_probe_assignments(result)
  assignments.size.should eq(expected_count)
  assignment = assignments.find { |node| common_assignment_probe_text(result, node) == expression }.not_nil!
  assignment.children.size.should eq(2)
  common_assignment_probe_text(result, tree.resolve(assignment.children[0])).should eq(target_text)
  common_assignment_probe_text(result, tree.resolve(assignment.children[1])).should eq(value_text)
  assignment
end

private def common_assignment_inline_result(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-assignment-inline", "mem://common-assignment-inline/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def common_assignment_equals_span(result : AdamasV2::ParseResult, source : String) : AdamasV2::SourceSpan
  offset = source.index('=').not_nil!.to_i64
  issue = result.issue.not_nil!
  span = issue.range.as(AdamasV2::SourceSpan)
  span.start_byte.should eq(offset)
  span.end_byte.should eq(offset + 1)
  span
end

describe "common assignment grammar corrected RED candidates" do
  it "preserves direct indexed assignment target, value order, and marker" do
    result = common_assignment_probe_complete!("direct_index_write")
    common_assignment_probe_write!(result, "items[0] = value", "items", "0", "value")
    result.tree.not_nil!.nodes.none? { |node| node.call_form.try(&.index_read?) == true }.should be_true
  end

  it "admits an indexed assignment as an if-arm statement" do
    result = common_assignment_probe_complete!("if_body_index_write")
    common_assignment_probe_write!(result, "items[0] = value", "items", "0", "value")
    result.tree.not_nil!.nodes.any?(&.kind.if?).should be_true
  end

  it "admits indexed assignments in nested callback bodies" do
    result = common_assignment_probe_complete!("nested_callback_index_write")
    common_assignment_probe_write!(result, "parents[index] = item", "parents", "index", "item")
    result.tree.not_nil!.nodes.count(&.kind.block?).should eq(2)
  end

  it "admits an indexed assignment in a Hash default callback" do
    result = common_assignment_probe_complete!("hash_default_index_write")
    common_assignment_probe_write!(result, "nodes[key] = [] of Int32", "nodes", "key", "[] of Int32")
    result.tree.not_nil!.nodes.any?(&.kind.block?).should be_true
  end

  it "admits an instance-variable receiver as an indexed target" do
    result = common_assignment_probe_complete!("ivar_base_index_write")
    common_assignment_probe_write!(result, "@items[index] = value", "@items", "index", "value")
  end

  it "keeps a nested indexed write reachable as the local assignment value" do
    result = common_assignment_probe_complete!("index_write_in_local_rhs")
    tree = result.tree.not_nil!
    common_assignment_probe_write!(result, "items[0] = value", "items", "0", "value")
    assignment = common_assignment_probe_assignment!(result, "result = items[0] = value", "result", "items[0] = value")
    tree.resolve(assignment.children.last).call_form.should eq(AdamasV2::CallForm::IndexWrite)
  end

  it "admits call expressions as the indexed receiver and index" do
    result = common_assignment_probe_complete!("call_receiver_and_index")
    common_assignment_probe_write!(result, "build_items()[next_index()] = value", "build_items()", "next_index()", "value")
  end

  it "keeps equality distinct from indexed assignment" do
    result = common_assignment_probe_complete!("equality_control")
    tree = result.tree.not_nil!
    tree.nodes.none? { |node| node.call_form.try(&.index_write?) == true }.should be_true
    tree.nodes.any? { |node| node.kind.call? && node.name == "==" }.should be_true
  end

  it "admits indexed compound assignment with a source-owned read target" do
    result = common_assignment_probe_complete!("indexed_compound_assignment")
    tree = result.tree.not_nil!
    assignment = tree.nodes.find(&.kind.op_assign?).not_nil!
    assignment.name.should eq("+")
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    target.name.should eq("[]")
    target.call_form.should eq(AdamasV2::CallForm::IndexRead)
    target.children.size.should eq(2)
    common_assignment_probe_text(result, tree.resolve(target.children[0])).should eq("items")
    common_assignment_probe_text(result, tree.resolve(target.children[1])).should eq("0")
    common_assignment_probe_text(result, tree.resolve(assignment.children.last)).should eq("value")
    common_assignment_probe_text(result, assignment).should eq("items[0] += value")
    operator_span = assignment.name_span.not_nil!
    operator_span.validate_for!(result.revision)
    String.new(result.revision.bytes[operator_span.start_byte.to_i...operator_span.end_byte.to_i]).should eq("+=")
  end

  it "right-associates local assignments without changing target and value slots" do
    result = common_assignment_probe_complete!("local_right_associative")
    outer = common_assignment_probe_assignment!(result, "left = middle = value", "left", "middle = value", 2)
    inner = common_assignment_probe_assignment!(result, "middle = value", "middle", "value", 2)
    result.tree.not_nil!.resolve(outer.children.last).ref.should eq(inner.ref)
  end

  it "right-associates indexed assignments through the shared target route" do
    result = common_assignment_probe_complete!("index_right_associative")
    outer = common_assignment_probe_write!(result, "items[0] = items[1] = value", "items", "0", "items[1] = value", 2)
    inner = common_assignment_probe_write!(result, "items[1] = value", "items", "1", "value", 2)
    result.tree.not_nil!.resolve(outer.children.last).ref.should eq(inner.ref)
  end

  it "rejects local self-initialization as syntax rather than publishing a binding" do
    common_assignment_probe_rejected!("local_self_initialization")
  end

  it "accepts a newline after equals and retains the indexed RHS" do
    result = common_assignment_probe_complete!("newline_after_equals")
    common_assignment_probe_write!(result, "items[0] = value", "items", "0", "value")
    common_assignment_probe_assignment!(result, "result =\n      items[0] = value", "result", "items[0] = value")
  end

  it "associates postfix if and unless around local assignments" do
    result = common_assignment_probe_complete!("local_postfix_controls")
    common_assignment_probe_assignments(result).size.should eq(2)
    nodes = result.tree.not_nil!.nodes
    nodes.any?(&.kind.if?).should be_true
    nodes.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::Unless }.should be_true
  end

  it "keeps postfix if around an indexed assignment outside the target" do
    result = common_assignment_probe_complete!("postfix_index_assignment")
    common_assignment_probe_write!(result, "items[0] = value", "items", "0", "value")
    result.tree.not_nil!.nodes.any?(&.kind.if?).should be_true
  end

  it "admits arithmetic in a nominal constant initializer" do
    result = common_assignment_probe_complete!("nominal_constant_rhs")
    tree = result.tree.not_nil!
    assignment = common_assignment_probe_assignment!(result, "CHUNK = 8 * 1024", "CHUNK", "8 * 1024")
    target = tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.nodes.any? { |node| node.kind.call? && node.name == "*" }.should be_true
  end

  it "admits ordinary instance-variable assignment" do
    result = common_assignment_probe_complete!("plain_ivar_write")
    assignment = common_assignment_probe_assignment!(result, "@value = value", "@value", "value")
    result.tree.not_nil!.resolve(assignment.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
  end

  it "admits ordinary class-variable assignment" do
    result = common_assignment_probe_complete!("plain_cvar_write")
    assignment = common_assignment_probe_assignment!(result, "@@value = value", "@@value", "value")
    result.tree.not_nil!.resolve(assignment.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ClassVariable)
  end

  it "rejects constant assignment from method scope" do
    common_assignment_probe_rejected!("constant_assignment_in_method")
  end

  it "rejects a grouped indexed assignment target" do
    common_assignment_probe_rejected!("grouped_index_target")
  end

  it "rejects a grouped binary expression as assignment target" do
    common_assignment_probe_rejected!("grouped_binary_assignment_target")
  end

  it "publishes receiver property assignment through the common assignment path" do
    exact = "class C\n  def run\n    @case_control_states.each { |state| state.contains_case = true }\n  end\nend\n"
    minimal = "class Probe\n  def run(state)\n    state.contains_case = true\n  end\nend\n"

    [exact, minimal].each_with_index do |source, index|
      result = common_assignment_inline_result(source, "receiver-property-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.root.should_not be_nil
      tree = result.tree.not_nil!
      writes = tree.nodes.select { |node| node.call_form == AdamasV2::CallForm::PropertyWrite }
      writes.size.should eq(1)
      writes.first.name.should eq("contains_case=")
    end
  end

  it "keeps explicit calls, grouped and binary receivers, and bare calls rejected as targets" do
    sources = [
      "class Probe\n  def run(state)\n    state.contains_case() = true\n  end\nend\n",
      "class Probe\n  def run(state)\n    (state.contains_case) = true\n  end\nend\n",
      "class Probe\n  def run(state)\n    state.contains_case + 1 = true\n  end\nend\n",
      "class Probe\n  def run\n    consume() = true\n  end\nend\n",
    ]

    sources.each_with_index do |source, index|
      result = common_assignment_inline_result(source, "invalid-assignment-target-#{index}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
      result.root.should be_nil
      result.tree.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::InvalidAssignmentTarget)
      common_assignment_equals_span(result, source)
    end
  end

  it "preserves local assignment as a Complete Assign with exact source and children" do
    source = "class Probe\n  def run\n    value = true\n  end\nend\n"
    result = common_assignment_inline_result(source, "local-assignment-control")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignments = tree.nodes.select(&.kind.assign?)
    assignments.size.should eq(1)
    assignment = assignments.first
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children[0])
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("value")
    value = tree.resolve(assignment.children[1])
    value.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    value.value.should eq("true")
    common_assignment_probe_text(result, assignment).should eq("value = true")
    common_assignment_probe_text(result, target).should eq("value")
    common_assignment_probe_text(result, value).should eq("true")
  end

  it "preserves assignment as a grouped binary operand" do
    result = common_assignment_probe_complete!("grouped_assignment_operand")
    common_assignment_probe_write!(result, "items[1] = value", "items", "1", "value")
    tree = result.tree.not_nil!
    tree.nodes.any? { |node| node.kind.call? && node.name == "+" }.should be_true
    tree.nodes.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::ExpressionsParen }.should be_true
  end

  it "rejects an operator expression before an ungrouped indexed assignment" do
    common_assignment_probe_rejected!("operator_before_assignment")
  end

  it "admits an indexed assignment as a parenthesized call argument" do
    result = common_assignment_probe_complete!("assignment_in_call_argument")
    write = common_assignment_probe_write!(result, "items[0] = value", "items", "0", "value")
    sink = result.tree.not_nil!.nodes.find { |node| node.kind.call? && node.name == "sink" }.not_nil!
    sink.children.any? { |child| child == write.ref }.should be_true
  end

  it "admits an assignment in the index argument of an indexed write" do
    result = common_assignment_probe_complete!("assignment_in_index_argument")
    write = common_assignment_probe_write!(result, "items[index = 0] = value", "items", "index = 0", "value")
    index = result.tree.not_nil!.resolve(write.children[1])
    index.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    common_assignment_probe_assignment!(result, "index = 0", "index", "0")
  end

  it "rejects an ungrouped assignment after logical and" do
    common_assignment_probe_rejected!("assignment_after_and")
  end

  it "admits a grouped assignment before logical and" do
    result = common_assignment_probe_complete!("grouped_assignment_before_and")
    common_assignment_probe_write!(result, "items[0] = value", "items", "0", "value")
    result.tree.not_nil!.nodes.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::And }.should be_true
  end

  it "rejects an ungrouped assignment after logical or" do
    common_assignment_probe_rejected!("assignment_after_or")
  end

  it "rejects assignments in direct ternary arms" do
    common_assignment_probe_rejected!("assignments_in_ternary_arms")
  end

  it "admits a ternary expression as an indexed assignment value" do
    result = common_assignment_probe_complete!("ternary_in_index_write_rhs")
    write = common_assignment_probe_write!(result, "items[0] = ready ? value : other", "items", "0", "ready ? value : other")
    result.tree.not_nil!.resolve(write.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Ternary)
  end

  it "rejects prefix not before an indexed assignment" do
    common_assignment_probe_rejected!("prefix_not_before_index_assignment")
  end

  it "admits an indexed assignment as a command-call argument" do
    result = common_assignment_probe_complete!("command_call_with_index_assignment")
    write = common_assignment_probe_write!(result, "items[0] = value", "items", "0", "value")
    sink = result.tree.not_nil!.nodes.find { |node| node.kind.call? && node.name == "sink" }.not_nil!
    sink.children.any? { |child| child == write.ref }.should be_true
  end

  it "rejects a binary expression between indexed writes in an assignment chain" do
    common_assignment_probe_rejected!("nested_operator_before_assignment")
  end
end
