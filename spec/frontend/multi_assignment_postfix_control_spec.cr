require "../spec_helper"

private def multi_assignment_postfix_control_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multi-assignment-postfix-control", "mem://multi-assignment/postfix/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def multi_assignment_postfix_control_complete!(source : String, label : String) : AdamasV2::ParseResult
  result = multi_assignment_postfix_control_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.root.should_not be_nil
  result.tree.should_not be_nil
  result
end

private def multi_assignment_postfix_control_unsupported!(source : String, label : String) : AdamasV2::ParseResult
  result = multi_assignment_postfix_control_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.code}: #{issue.message}" }
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{detail}"
  result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  result.root.should be_nil
  result.tree.should be_nil
  result
end

private def multi_assignment_postfix_control_text(
  result : AdamasV2::ParseResult,
  span : AdamasV2::SourceSpan,
) : String
  span.validate_for!(result.revision)
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def multi_assignment_postfix_control_node!(
  result : AdamasV2::ParseResult,
  expression : String,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  matches = tree.nodes.select(&.kind.multi_assign?).select do |node|
    multi_assignment_postfix_control_text(result, node.span) == expression
  end
  matches.size.should eq(1)
  matches.first
end

private def multi_assignment_postfix_control_wrapper!(
  tree : AdamasV2::SyntaxTree,
  assignment : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  wrappers = tree.nodes.select do |node|
    next false unless node.kind == kind && node.children.size == 3
    tree.resolve(node.children[1]).ref == assignment.ref
  end
  wrappers.size.should eq(1)
  wrapper = wrappers.first
  tree.resolve(wrapper.children[0]).ref.should_not eq(assignment.ref)
  tree.resolve(wrapper.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Nop)
  wrapper
end

private def multi_assignment_postfix_control_targets!(
  tree : AdamasV2::SyntaxTree,
  assignment : AdamasV2::SyntaxNode,
  names : Array(String),
  kinds : Array(AdamasV2::SyntaxNodeKind),
) : Nil
  layout = assignment.multi_assignment_layout.not_nil!
  layout.target_count.should eq(names.size)
  targets = assignment.children[0...layout.target_count].map { |ref| tree.resolve(ref) }
  targets.map(&.name).should eq(names)
  targets.map(&.kind).should eq(kinds)
end

describe "multi-assignment postfix control" do
  it "admits postfix if and unless on root and receiver-free method statements" do
    cases = {
      {"root-if", "left, right = 1, 2 if ready?\n", "left, right = 1, 2", "left, right = 1, 2 if ready?", AdamasV2::SyntaxNodeKind::If},
      {"root-unless", "left, right = pair(3, 4) unless done?\n", "left, right = pair(3, 4)", "left, right = pair(3, 4) unless done?", AdamasV2::SyntaxNodeKind::Unless},
      {"method-if", "def run\n  left, right = 5, 6 if ready?\nend\n", "left, right = 5, 6", "left, right = 5, 6 if ready?", AdamasV2::SyntaxNodeKind::If},
      {"method-unless", "def run\n  left, right = 7, 8 unless done?\nend\n", "left, right = 7, 8", "left, right = 7, 8 unless done?", AdamasV2::SyntaxNodeKind::Unless},
    }

    cases.each do |label, source, assignment_source, wrapper_source, kind|
      result = multi_assignment_postfix_control_complete!(source, label)
      tree = result.tree.not_nil!
      assignment = multi_assignment_postfix_control_node!(result, assignment_source)
      multi_assignment_postfix_control_targets!(
        tree,
        assignment,
        ["left", "right"],
        [AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::Var]
      )
      wrapper = multi_assignment_postfix_control_wrapper!(tree, assignment, kind)
      multi_assignment_postfix_control_text(result, wrapper.span).should eq(wrapper_source)
      wrapper.span.start_byte.should eq(assignment.span.start_byte)
      wrapper.span.end_byte.should be > assignment.span.end_byte
    end
  end

  it "retains mixed targets and grouped RHS delimiters beneath the postfix wrapper" do
    source = "class Probe\n  def run(flag)\n    left, @right = (1), (2) if flag\n  end\nend\n"
    result = multi_assignment_postfix_control_complete!(source, "mixed-grouped-rhs")
    tree = result.tree.not_nil!
    assignment = multi_assignment_postfix_control_node!(result, "left, @right = (1), (2)")
    multi_assignment_postfix_control_targets!(
      tree,
      assignment,
      ["left", "@right"],
      [AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::InstanceVariable]
    )
    values = assignment.children[2..].map { |ref| tree.resolve(ref) }
    values.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::ExpressionsParen, AdamasV2::SyntaxNodeKind::ExpressionsParen])
    values.map { |node| multi_assignment_postfix_control_text(result, node.span) }.should eq(["(1)", "(2)"])
    wrapper = multi_assignment_postfix_control_wrapper!(tree, assignment, AdamasV2::SyntaxNodeKind::If)
    multi_assignment_postfix_control_text(result, wrapper.span).should end_with("if flag")
  end

  it "keeps the assignment's raw end before a consumed Break close while postfix owns the full source" do
    baseline = "left, right = 0, 1 + break(2)\n"
    baseline_result = multi_assignment_postfix_control_complete!(baseline, "break-close-baseline")
    baseline_assignment = multi_assignment_postfix_control_node!(baseline_result, "left, right = 0, 1 + break(2")
    multi_assignment_postfix_control_text(baseline_result, baseline_assignment.span).should eq("left, right = 0, 1 + break(2")

    source = "left, right = 0, 1 + break(2) if ready?\n"
    result = multi_assignment_postfix_control_complete!(source, "break-close-postfix")
    tree = result.tree.not_nil!
    assignment = multi_assignment_postfix_control_node!(result, "left, right = 0, 1 + break(2")
    break_node = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::Break && node.span.start_byte >= assignment.span.start_byte
    end.not_nil!
    multi_assignment_postfix_control_text(result, break_node.span).should eq("break(2")
    wrapper = multi_assignment_postfix_control_wrapper!(tree, assignment, AdamasV2::SyntaxNodeKind::If)
    multi_assignment_postfix_control_text(result, wrapper.span).should eq("left, right = 0, 1 + break(2) if ready?")
    wrapper.span.end_byte.should eq(source.index("\n").not_nil!.to_i64)
  end

  it "parses the postfix body before its condition for root and method local classifications" do
    cases = {
      {"root-body-binds-condition", "left, right = condition, condition if condition = 1\ncondition\n", "root"},
      {"method-body-binds-condition", "def run\n  left, right = condition, condition if condition = 1\n  condition\nend\n", "method"},
    }
    cases.each do |label, source, _host|
      result = multi_assignment_postfix_control_complete!(source, label)
      tree = result.tree.not_nil!
      assignment = multi_assignment_postfix_control_node!(result, "left, right = condition, condition")
      values = assignment.children[2..].map { |ref| tree.resolve(ref) }
      values.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Call, AdamasV2::SyntaxNodeKind::Call])
      values.map(&.name).should eq(["condition", "condition"])
      wrapper = multi_assignment_postfix_control_wrapper!(tree, assignment, AdamasV2::SyntaxNodeKind::If)
      condition = tree.resolve(wrapper.children[0])
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
      condition.children.map { |ref| tree.resolve(ref).kind }.should eq([
        AdamasV2::SyntaxNodeKind::Var,
        AdamasV2::SyntaxNodeKind::NumberLiteral,
      ])
      later = tree.nodes.select do |node|
        node.kind == AdamasV2::SyntaxNodeKind::Var && node.name == "condition" && node.span.start_byte > wrapper.span.end_byte
      end
      later.size.should eq(1)
    end
  end

  it "reads a target local in the postfix condition after body publication at root and in a method" do
    cases = {
      {"root-target-condition", "left, right = 1, 2 if left\nleft\n", "root"},
      {"method-target-condition", "def run\n  left, right = 1, 2 if left\n  left\nend\n", "method"},
    }
    cases.each do |label, source, _host|
      result = multi_assignment_postfix_control_complete!(source, label)
      tree = result.tree.not_nil!
      assignment = multi_assignment_postfix_control_node!(result, "left, right = 1, 2")
      wrapper = multi_assignment_postfix_control_wrapper!(tree, assignment, AdamasV2::SyntaxNodeKind::If)
      condition = tree.resolve(wrapper.children[0])
      condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
      condition.name.should eq("left")
      later = tree.nodes.select do |node|
        node.kind == AdamasV2::SyntaxNodeKind::Var && node.name == "left" && node.span.start_byte > wrapper.span.end_byte
      end
      later.size.should eq(1)
    end
  end

  it "allows an inner postfix member in an admitted prefix control body" do
    source = "def run\n  if enabled\n    left, right = 1, 2 unless done?\n  end\nend\n"
    result = multi_assignment_postfix_control_complete!(source, "prefix-if-postfix-unless")
    tree = result.tree.not_nil!
    assignment = multi_assignment_postfix_control_node!(result, "left, right = 1, 2")
    wrapper = multi_assignment_postfix_control_wrapper!(tree, assignment, AdamasV2::SyntaxNodeKind::Unless)
    multi_assignment_postfix_control_text(result, wrapper.span).should eq("left, right = 1, 2 unless done?")
  end

  it "allows postfix MultiAssign inside a prefix loop body" do
    source = "def run\n  while ready\n    left, right = 1, 2 if done?\n  end\nend\n"
    result = multi_assignment_postfix_control_complete!(source, "prefix-while-postfix-if")
    tree = result.tree.not_nil!
    assignment = multi_assignment_postfix_control_node!(result, "left, right = 1, 2")
    wrapper = multi_assignment_postfix_control_wrapper!(tree, assignment, AdamasV2::SyntaxNodeKind::If)
    multi_assignment_postfix_control_text(result, wrapper.span).should eq("left, right = 1, 2 if done?")
  end

  it "admits postfix MultiAssign inside root CallBlock bodies" do
    cases = {
      {"receiver-call-block", "items.each { left, right = 1, 2 if ready? }\n", "each"},
      {"ordinary-proc-name-call-block", "proc { left, right = 1, 2 if ready? }\n", "proc"},
    }

    cases.each do |label, source, callee_name|
      result = multi_assignment_postfix_control_complete!(source, label)
      tree = result.tree.not_nil!
      tree.nodes.count(&.kind.call_with_block?).should eq(1)
      tree.nodes.any? { |node| node.kind.call? && node.name == callee_name }.should be_true
      assignment = multi_assignment_postfix_control_node!(result, "left, right = 1, 2")
      multi_assignment_postfix_control_targets!(
        tree,
        assignment,
        ["left", "right"],
        [AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::Var]
      )
      wrapper = multi_assignment_postfix_control_wrapper!(tree, assignment, AdamasV2::SyntaxNodeKind::If)
      multi_assignment_postfix_control_text(result, wrapper.span).should eq("left, right = 1, 2 if ready?")
      condition = tree.resolve(wrapper.children[0])
      condition.kind.call?.should be_true
      condition.name.should eq("ready?")
    end
  end

  it "keeps postfix MultiAssign out of expression and unadmitted host slots" do
    sources = {
      {"grouped-call-argument", "consume((left, right = 1, 2)) if ready?\n"},
      {"scalar-rhs", "result = (left, right = 1, 2 if ready?)\n"},
      {"prefix-condition", "if (left, right = 1, 2 if ready?)\n  1\nend\n"},
      {"array-element", "[left, right = 1, 2 if ready?]\n"},
      {"postfix-while", "left, right = 1, 2 while ready?\n"},
      {"proc-literal", "callback = ->(seed : Int32) { left, right = 1, seed if ready? }\n"},
    }
    sources.each do |label, source|
      multi_assignment_postfix_control_unsupported!(source, label)
    end
  end
end
