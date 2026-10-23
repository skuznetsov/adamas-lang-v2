require "../spec_helper"

module AdamasV2
  class MultiAssignmentControlBodyMembershipProbe
    def self.direct_member?(tree : SyntaxTree, statement : SyntaxNode) : Bool
      parent_index = Array(Int32).new(tree.nodes.size, -1)
      tree.nodes.each_with_index do |parent, parent_index_value|
        parent.children.each do |child|
          parent_index[child.index.to_i32] = parent_index_value.to_i32
        end
      end

      source_index = IfChainSourceIndex.new(tree.revision)
      sealed_if_members = IfChainOwnershipValidator.new(
        tree.revision,
        tree.nodes,
        source_index,
      ).validate_ownership!
      prefix_loop_validator = PrefixLoopSourceShapeValidator.new(
        tree.revision,
        SyntaxSourceLayout.new(tree.revision),
        tree.nodes,
        source_index,
      )
      membership = StatementMembershipIndex.new(
        tree.revision,
        tree.nodes,
        tree.root,
        parent_index,
        sealed_if_members,
        prefix_loop_validator,
      )
      membership.direct_statement?(statement.ref)
    end
  end
end

private def multi_assignment_control_body_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("multi-assignment-control-body", "mem://multi-assignment-control-body/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def multi_assignment_control_body_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = multi_assignment_control_body_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def multi_assignment_control_body_unsupported!(source : String, label : String) : AdamasV2::ParseResult
  result = multi_assignment_control_body_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{label}: #{result.issue.try(&.message)}"
  result.tree.should be_nil
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
  issue_span = issue.range.as(AdamasV2::SourceSpan)
  issue_span.validate_for!(result.revision)
  issue_span.end_byte.should be > issue_span.start_byte
  result
end

private def multi_assignment_control_body_text(
  tree : AdamasV2::SyntaxTree,
  node : AdamasV2::SyntaxNode,
) : String
  span = node.span
  span.validate_for!(tree.revision)
  String.new(tree.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def multi_assignment_control_body_direct_member?(
  tree : AdamasV2::SyntaxTree,
  statement : AdamasV2::SyntaxNode,
) : Bool
  AdamasV2::MultiAssignmentControlBodyMembershipProbe.direct_member?(tree, statement)
end

private def multi_assignment_control_body_statements(
  tree : AdamasV2::SyntaxTree,
  control : AdamasV2::SyntaxNode,
) : Array(AdamasV2::SyntaxNode)
  control.kind.in?(AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::Unless,
    AdamasV2::SyntaxNodeKind::While, AdamasV2::SyntaxNodeKind::Until).should be_true
  control.children.size.should eq(control.kind.if? || control.kind.unless? ? 3 : 2)
  body = tree.resolve(control.children[1])
  body.kind.expressions? ? body.children.map { |ref| tree.resolve(ref) } : [body]
end

private def multi_assignment_control_body_assert_assignment!(
  tree : AdamasV2::SyntaxTree,
  statement : AdamasV2::SyntaxNode,
  source_text : String,
  targets : Array(String),
) : AdamasV2::SyntaxNode
  statement.kind.should eq(AdamasV2::SyntaxNodeKind::MultiAssign)
  multi_assignment_control_body_text(tree, statement).should eq(source_text)
  multi_assignment_control_body_direct_member?(tree, statement).should be_true
  layout = statement.multi_assignment_layout.not_nil!
  layout.target_count.should eq(targets.size)
  statement.children.size.should be > layout.target_count
  target_nodes = statement.children[0...layout.target_count].map { |ref| tree.resolve(ref) }
  target_nodes.map(&.kind).should eq(Array.new(targets.size, AdamasV2::SyntaxNodeKind::Var))
  target_nodes.map(&.name).should eq(targets)
  statement
end

private def multi_assignment_control_body_assert_root_control!(
  tree : AdamasV2::SyntaxTree,
  keyword : String,
  kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  matches = tree.nodes.select { |node| node.kind == kind && multi_assignment_control_body_text(tree, node).starts_with?(keyword) }
  matches.size.should eq(1)
  control = matches.first
  control.span.start_byte.should eq(0_i64)
  if kind.if? || kind.unless?
    ending = control.end_span.not_nil!
    ending.validate_for!(tree.revision)
    String.new(tree.revision.bytes[ending.start_byte.to_i...ending.end_byte.to_i]).should eq("end")
  else
    control.span.end_byte.should be <= tree.revision.bytes.size.to_i64
    control.span.end_byte.should be >= 3_i64
    ending_start = control.span.end_byte - 3_i64
    String.new(tree.revision.bytes[ending_start.to_i...control.span.end_byte.to_i]).should eq("end")
    if control.span.end_byte < tree.revision.bytes.size.to_i64
      tree.revision.bytes[control.span.end_byte.to_i].should eq('\n'.ord.to_u8)
    end
  end
  control
end

describe "local multi-assignment in root control bodies" do
  it "admits a singleton local assignment in a root If body" do
    source = "if true\n  left, right = 1, 2\nend\n"
    tree = multi_assignment_control_body_complete!(source, "root-if-singleton")
    control = multi_assignment_control_body_assert_root_control!(tree, "if", AdamasV2::SyntaxNodeKind::If)
    statements = multi_assignment_control_body_statements(tree, control)
    statements.size.should eq(1)
    multi_assignment_control_body_assert_assignment!(tree, statements.first, "left, right = 1, 2", ["left", "right"])
  end

  it "admits a singleton local assignment in a root Unless body" do
    source = "unless false\n  left, right = 3, 4\nend\n"
    tree = multi_assignment_control_body_complete!(source, "root-unless-singleton")
    control = multi_assignment_control_body_assert_root_control!(tree, "unless", AdamasV2::SyntaxNodeKind::Unless)
    statements = multi_assignment_control_body_statements(tree, control)
    statements.size.should eq(1)
    multi_assignment_control_body_assert_assignment!(tree, statements.first, "left, right = 3, 4", ["left", "right"])
  end

  it "admits a singleton local assignment in a root While body" do
    source = "while false\n  left, right = 5, 6\nend\n"
    tree = multi_assignment_control_body_complete!(source, "root-while-singleton")
    control = multi_assignment_control_body_assert_root_control!(tree, "while", AdamasV2::SyntaxNodeKind::While)
    statements = multi_assignment_control_body_statements(tree, control)
    statements.size.should eq(1)
    multi_assignment_control_body_assert_assignment!(tree, statements.first, "left, right = 5, 6", ["left", "right"])
  end

  it "admits a singleton local assignment in a root Until body" do
    source = "until true\n  left, right = 7, 8\nend\n"
    tree = multi_assignment_control_body_complete!(source, "root-until-singleton")
    control = multi_assignment_control_body_assert_root_control!(tree, "until", AdamasV2::SyntaxNodeKind::Until)
    statements = multi_assignment_control_body_statements(tree, control)
    statements.size.should eq(1)
    multi_assignment_control_body_assert_assignment!(tree, statements.first, "left, right = 7, 8", ["left", "right"])
  end

  it "preserves statement order and local reads across a multi-assignment body sequence" do
    source = "if true\n  left, right = 1, 2\n  left, right = right, left\nend\n"
    tree = multi_assignment_control_body_complete!(source, "root-if-sequence")
    control = multi_assignment_control_body_assert_root_control!(tree, "if", AdamasV2::SyntaxNodeKind::If)
    statements = multi_assignment_control_body_statements(tree, control)
    statements.size.should eq(2)
    first = multi_assignment_control_body_assert_assignment!(tree, statements[0], "left, right = 1, 2", ["left", "right"])
    second = multi_assignment_control_body_assert_assignment!(tree, statements[1], "left, right = right, left", ["left", "right"])
    second.span.start_byte.should be > first.span.end_byte
    rhs = second.children[2..].map { |ref| tree.resolve(ref) }
    rhs.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::Var])
    rhs.map(&.name).should eq(["right", "left"])
  end

  it "admits local assignments in each source-linked If and elsif branch" do
    source = "if true\n  left, right = 1, 2\nelsif false\n  left, right = 3, 4\nelse\n  left, right = 5, 6\nend\n"
    tree = multi_assignment_control_body_complete!(source, "root-if-elsif-sequence")
    first = multi_assignment_control_body_assert_root_control!(tree, "if", AdamasV2::SyntaxNodeKind::If)
    second = tree.resolve(first.children[2])
    second.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    multi_assignment_control_body_text(tree, second).should start_with("elsif false")
    first.end_span.should eq(second.end_span)

    first_statements = multi_assignment_control_body_statements(tree, first)
    second_statements = multi_assignment_control_body_statements(tree, second)
    first_statements.size.should eq(1)
    second_statements.size.should eq(1)
    multi_assignment_control_body_assert_assignment!(tree, first_statements.first, "left, right = 1, 2", ["left", "right"])
    multi_assignment_control_body_assert_assignment!(tree, second_statements.first, "left, right = 3, 4", ["left", "right"])

    else_body = tree.resolve(second.children[2])
    else_body.kind.multi_assign?.should be_true
    multi_assignment_control_body_assert_assignment!(tree, else_body, "left, right = 5, 6", ["left", "right"])
  end

  it "admits a local assignment in a prefix control nested in another control body" do
    source = "while false\n  if true\n    left, right = 7, 8\n  end\nend\n"
    tree = multi_assignment_control_body_complete!(source, "root-nested-if-in-while")
    outer = multi_assignment_control_body_assert_root_control!(tree, "while", AdamasV2::SyntaxNodeKind::While)
    outer_body = multi_assignment_control_body_statements(tree, outer)
    outer_body.size.should eq(1)
    inner = outer_body.first
    inner.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    inner_body = multi_assignment_control_body_statements(tree, inner)
    inner_body.size.should eq(1)
    multi_assignment_control_body_assert_assignment!(tree, inner_body.first, "left, right = 7, 8", ["left", "right"])
  end

  it "admits local assignments in a receiver-free method control body" do
    source = "class ControlBodyMembershipProbe\n  def run(flag : Bool) : Int32\n    if flag\n      left, right = 9, 10\n    end\n    0\n  end\nend\n"
    tree = multi_assignment_control_body_complete!(source, "method-if-singleton")
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    body = tree.resolve(method.children.last)
    body.kind.method_body?.should be_true
    control = tree.nodes.find do |node|
      node.kind.if? && multi_assignment_control_body_text(tree, node).starts_with?("if flag")
    end.not_nil!
    method.span.start_byte.should be < control.span.start_byte
    statements = multi_assignment_control_body_statements(tree, control)
    statements.size.should eq(1)
    multi_assignment_control_body_assert_assignment!(tree, statements.first, "left, right = 9, 10", ["left", "right"])
  end

  it "keeps a prefix If inside a method Call argument as its own statement owner" do
    scalar_source = "class ControlBodyCallArgumentProbe\n  def run(flag : Bool) : Int32\n    consume(if flag\n      1\n    end)\n    0\n  end\nend\n"
    scalar_result = multi_assignment_control_body_parse(scalar_source, "call-argument-if-scalar-donor")
    scalar_result.status.should eq(AdamasV2::ParseStatus::Complete), scalar_result.issue.try(&.message)
    scalar_result.issue.should be_nil

    source = "class ControlBodyCallArgumentProbe\n  def run(flag : Bool) : Int32\n    consume(if flag\n      left, right = 11, 12\n    end)\n    0\n  end\nend\n"
    tree = multi_assignment_control_body_complete!(source, "call-argument-if-local-assignment")
    control = tree.nodes.find do |node|
      node.kind.if? && multi_assignment_control_body_text(tree, node).starts_with?("if flag")
    end.not_nil!
    call = tree.nodes.find do |node|
      node.kind.call? && node.name == "consume" && node.children.includes?(control.ref)
    end.not_nil!
    call.children.should contain(control.ref)
    multi_assignment_control_body_direct_member?(tree, control).should be_false

    statements = multi_assignment_control_body_statements(tree, control)
    statements.size.should eq(1)
    multi_assignment_control_body_assert_assignment!(tree, statements.first, "left, right = 11, 12", ["left", "right"])
  end

  it "does not grant local control-body membership to a receiver-bearing method" do
    scalar_source = "class ControlBodyReceiverMethodProbe\n  def self.run : Int32\n    if true\n      1\n    end\n    0\n  end\nend\n"
    scalar_result = multi_assignment_control_body_parse(scalar_source, "receiver-method-if-scalar-donor")
    scalar_result.status.should eq(AdamasV2::ParseStatus::Complete), scalar_result.issue.try(&.message)
    scalar_result.issue.should be_nil

    source = "class ControlBodyReceiverMethodProbe\n  def self.run : Int32\n    if true\n      left, right = 1, 2\n    end\n    0\n  end\nend\n"
    multi_assignment_control_body_unsupported!(source, "receiver-method-if-local-multi-assignment")
  end

  it "admits direct If, Unless, While, and Until members in a method body" do
    source = "class ControlBodyMembershipProbe\n  def run(flag : Bool) : Int32\n    if flag\n      left, right = 1, 2\n    end\n    unless flag\n      left, right = 3, 4\n    end\n    while false\n      left, right = 5, 6\n    end\n    until true\n      left, right = 7, 8\n    end\n    0\n  end\nend\n"
    tree = multi_assignment_control_body_complete!(source, "method-all-direct-control-kinds")
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    body = tree.resolve(method.children.last)
    body.kind.method_body?.should be_true
    body_content = tree.resolve(body.children.first)
    statements = if body_content.kind.expressions?
                   body_content.children.map { |ref| tree.resolve(ref) }
                 else
                   [body_content]
                 end

    {
      {AdamasV2::SyntaxNodeKind::If, "if flag", "left, right = 1, 2"},
      {AdamasV2::SyntaxNodeKind::Unless, "unless flag", "left, right = 3, 4"},
      {AdamasV2::SyntaxNodeKind::While, "while false", "left, right = 5, 6"},
      {AdamasV2::SyntaxNodeKind::Until, "until true", "left, right = 7, 8"},
    }.each do |kind, header, assignment_source|
      control = statements.find do |statement|
        statement.kind == kind && multi_assignment_control_body_text(tree, statement).starts_with?(header)
      end.not_nil!
      body_statements = multi_assignment_control_body_statements(tree, control)
      body_statements.size.should eq(1)
      multi_assignment_control_body_assert_assignment!(tree, body_statements.first, assignment_source, ["left", "right"])
    end
  end

  it "keeps a nested local assignment unsupported inside an admitted method CallBlock" do
    admitted_block_source = "class ControlBodyMembershipProbe\n  def run(flag : Bool) : Int32\n    @receiver.work() do\n      if flag\n        left = 11\n      end\n    end\n    0\n  end\nend\n"
    admitted_block = multi_assignment_control_body_parse(admitted_block_source, "method-call-block-control-donor")
    admitted_block.status.should eq(AdamasV2::ParseStatus::Complete), admitted_block.issue.try(&.message)
    admitted_block.tree.not_nil!.nodes.any?(&.kind.call_with_block?).should be_true

    source = "class ControlBodyMembershipProbe\n  def run(flag : Bool) : Int32\n    @receiver.work() do\n      if flag\n        left, right = 11, 12\n      end\n    end\n    0\n  end\nend\n"
    result = multi_assignment_control_body_parse(source, "method-call-block-nested-if")
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue_span = issue.range.as(AdamasV2::SourceSpan)
    issue_span.validate_for!(result.revision)
    issue_span.end_byte.should be > issue_span.start_byte
  end

  it "keeps Case arm assignment outside the shared control-body admission" do
    scalar = <<-CRYSTAL
      class ControlBodyCaseBoundaryProbe
        def run
          case 1
          when 1
            work
          end
        end
      end
      CRYSTAL
    scalar_result = multi_assignment_control_body_parse(scalar, "case-arm-scalar-donor")
    scalar_result.status.should eq(AdamasV2::ParseStatus::Complete), scalar_result.issue.try(&.message)
    scalar_result.issue.should be_nil

    work_line = scalar.lines.find { |line| line.strip == "work" }.not_nil!
    multi_assignment = scalar.sub(work_line, work_line.sub("work", "left, right = 1, 2"))
    multi_assignment.should_not eq(scalar)
    multi_assignment_control_body_unsupported!(multi_assignment, "case-arm-local-multi-assignment")
  end

  it "keeps rescue-arm assignment outside the shared control-body admission" do
    scalar = <<-CRYSTAL
      class ControlBodyRescueBoundaryProbe
        def run
          begin
            work
          rescue Fault
            recover
          end
        end
      end
      CRYSTAL
    scalar_result = multi_assignment_control_body_parse(scalar, "rescue-arm-scalar-donor")
    scalar_result.status.should eq(AdamasV2::ParseStatus::Complete), scalar_result.issue.try(&.message)
    scalar_result.issue.should be_nil

    recover_line = scalar.lines.find { |line| line.strip == "recover" }.not_nil!
    multi_assignment = scalar.sub(recover_line, recover_line.sub("recover", "left, right = 1, 2"))
    multi_assignment.should_not eq(scalar)
    multi_assignment_control_body_unsupported!(multi_assignment, "rescue-arm-local-multi-assignment")
  end

  it "keeps protected Begin assignment outside the shared control-body admission" do
    scalar = <<-CRYSTAL
      class ControlBodyBeginBoundaryProbe
        def run
          begin
            work
          ensure
            cleanup
          end
        end
      end
      CRYSTAL
    scalar_result = multi_assignment_control_body_parse(scalar, "begin-protected-scalar-donor")
    scalar_result.status.should eq(AdamasV2::ParseStatus::Complete), scalar_result.issue.try(&.message)
    scalar_result.issue.should be_nil

    work_line = scalar.lines.find { |line| line.strip == "work" }.not_nil!
    multi_assignment = scalar.sub(work_line, work_line.sub("work", "left, right = 1, 2"))
    multi_assignment.should_not eq(scalar)
    multi_assignment_control_body_unsupported!(multi_assignment, "begin-protected-local-multi-assignment")
  end
end
