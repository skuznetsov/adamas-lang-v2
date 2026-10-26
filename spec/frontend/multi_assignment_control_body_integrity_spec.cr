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
      exception_handler_owner = ExceptionHandlerOwnershipValidator.new(
        tree.revision,
        tree.nodes,
        tree.root,
        ExceptionHandlerSourceIndex.new(tree.revision),
      )
      exception_handler_owner.validate_ownership!(parent_index)
      layout = SyntaxSourceLayout.new(tree.revision)
      call_block_source_shape = CallBlockSourceShapeValidator.new(
        tree.revision,
        layout,
        tree.nodes,
      )
      call_block_owner = CallBlockOwnerValidator.new(
        tree.revision,
        tree.nodes,
        tree.root,
        call_block_source_shape,
        [] of VisibilityReceiverMethodOwnerFact?,
        prefix_loop_validator,
      )
      call_block_owner.validate_ownership!(parent_index)
      membership = StatementMembershipIndex.new(
        tree.revision,
        tree.nodes,
        tree.root,
        parent_index,
        sealed_if_members,
        prefix_loop_validator,
        exception_handler_owner,
        call_block_owner.common_owner_route_mask,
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
  previous_target_end = statement.span.start_byte
  target_nodes.each_with_index do |target, index|
    target.span.validate_for!(tree.revision)
    target.span.start_byte.should be >= previous_target_end
    target.span.start_byte.should be > previous_target_end if index > 0
    target.span.end_byte.should be <= layout.assignment_span.start_byte
    source_target = String.new(tree.revision.bytes[target.span.start_byte.to_i...target.span.end_byte.to_i])
    source_target.should eq(targets[index])
    previous_target_end = target.span.end_byte
  end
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

  it "admits a scanner-shaped tuple assignment in an explicit-receiver While body" do
    source = "class ControlBodyReceiverMethodProbe\n  def self.scan(position, limit_byte, start_byte, lexical, template)\n    position, limit_byte = limit_byte, position\n    while position < limit_byte\n      lexical, word_finish = observe_byte(1)\n      if word_finish > position\n        position = word_finish\n      else\n        position += 1\n      end\n    end\n  end\nend\n"
    tree = multi_assignment_control_body_complete!(source, "receiver-method-scanner-while")
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.children.size.should eq(3)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    method_body = tree.resolve(method.children.last)
    method_body.kind.method_body?.should be_true
    direct_body = tree.resolve(method_body.children.first)
    direct_statements = direct_body.kind.expressions? ? direct_body.children.map { |ref| tree.resolve(ref) } : [direct_body]
    direct_assignment = direct_statements.find(&.kind.multi_assign?).not_nil!
    multi_assignment_control_body_assert_assignment!(
      tree,
      direct_assignment,
      "position, limit_byte = limit_byte, position",
      ["position", "limit_byte"]
    )

    control = tree.nodes.find do |node|
      node.kind.while? && multi_assignment_control_body_text(tree, node).starts_with?("while position < limit_byte")
    end.not_nil!
    multi_assignment_control_body_direct_member?(tree, control).should be_true
    statements = multi_assignment_control_body_statements(tree, control)
    assignment = statements.find(&.kind.multi_assign?).not_nil!
    multi_assignment_control_body_assert_assignment!(
      tree,
      assignment,
      "lexical, word_finish = observe_byte(1)",
      ["lexical", "word_finish"]
    )
    rhs = assignment.children[2..].map { |ref| tree.resolve(ref) }
    rhs.size.should eq(1)
    rhs.first.kind.call?.should be_true
    multi_assignment_control_body_text(tree, rhs.first).should eq("observe_byte(1)")
  end

  it "admits a direct tuple assignment in method-tail rescue bodies" do
    { {"def self.load", true}, {"def run", false} }.each do |header, has_receiver|
      source = <<-CRYSTAL
        class ReceiverMethodTailRescueProbe
          #{header}
            left, right = consume(
              1,
              2,
            )
          rescue error : Exception
            0
          end
        end
        CRYSTAL
      label = has_receiver ? "self" : "receiver-free"
      tree = multi_assignment_control_body_complete!(source, "method-tail-rescue-multiline-rhs-#{label}")
      method = tree.nodes.find(&.kind.method_def?).not_nil!
      if has_receiver
        method.children.size.should eq(3)
        tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
      else
        method.children.size.should eq(2)
      end
      assignment = tree.nodes.find(&.kind.multi_assign?).not_nil!
      multi_assignment_control_body_direct_member?(tree, assignment).should be_true
    end
  end

  it "uses the same target and binding rules for direct and nested controls in a private self method" do
    source = "class ControlBodyReceiverMethodProbe\n  private def self.run(flag : Bool)\n    left = 1\n    right = 2\n    left, fresh = flag, fresh\n    fresh\n    if flag\n      left, right = right, left\n    end\n    unless flag\n      left, right = right, left\n    end\n    while flag\n      left, right, extra = right, left, flag\n      if flag\n        left, right = right, left\n        extra\n      end\n      flag = false\n    end\n    until flag\n      left, right = right, left\n    end\n    left\n  end\nend\n"
    tree = multi_assignment_control_body_complete!(source, "receiver-method-control-matrix")
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    method.children.size.should eq(3)
    tree.resolve(method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    body = tree.resolve(method.children.last)
    body.kind.method_body?.should be_true
    content = tree.resolve(body.children.first)
    method_statements = content.kind.expressions? ? content.children.map { |ref| tree.resolve(ref) } : [content]

    direct_assignment = method_statements.find(&.kind.multi_assign?).not_nil!
    multi_assignment_control_body_assert_assignment!(tree, direct_assignment, "left, fresh = flag, fresh", ["left", "fresh"])
    direct_rhs = direct_assignment.children[2..].map { |ref| tree.resolve(ref) }
    direct_rhs.map(&.kind).should eq([AdamasV2::SyntaxNodeKind::Var, AdamasV2::SyntaxNodeKind::Var])
    direct_rhs.map(&.name).should eq(["flag", "fresh"])
    following_fresh_read = method_statements.find do |statement|
      statement.kind.var? && statement.name == "fresh"
    end.not_nil!
    following_fresh_read.name.should eq("fresh")

    {
      {AdamasV2::SyntaxNodeKind::If, "if flag", "left, right = right, left", ["left", "right"]},
      {AdamasV2::SyntaxNodeKind::Unless, "unless flag", "left, right = right, left", ["left", "right"]},
      {AdamasV2::SyntaxNodeKind::While, "while flag", "left, right, extra = right, left, flag", ["left", "right", "extra"]},
      {AdamasV2::SyntaxNodeKind::Until, "until flag", "left, right = right, left", ["left", "right"]},
    }.each do |kind, header, assignment_source, target_names|
      control = method_statements.find do |statement|
        statement.kind == kind && multi_assignment_control_body_text(tree, statement).starts_with?(header)
      end.not_nil!
      multi_assignment_control_body_direct_member?(tree, control).should be_true
      statements = multi_assignment_control_body_statements(tree, control)
      assignments = statements.select(&.kind.multi_assign?)
      assignments.size.should eq(1)
      assignment = multi_assignment_control_body_assert_assignment!(tree, assignments.first, assignment_source, target_names)
      rhs = assignment.children[assignment.multi_assignment_layout.not_nil!.target_count..].map { |ref| tree.resolve(ref) }
      rhs.map(&.kind).should eq(Array.new(target_names.size, AdamasV2::SyntaxNodeKind::Var))
      expected_rhs = kind.while? ? ["right", "left", "flag"] : ["right", "left"]
      rhs.map(&.name).should eq(expected_rhs)
    end

    while_node = method_statements.find(&.kind.while?).not_nil!
    while_statements = multi_assignment_control_body_statements(tree, while_node)
    nested_if = while_statements.find(&.kind.if?).not_nil!
    multi_assignment_control_body_direct_member?(tree, nested_if).should be_true
    nested_statements = multi_assignment_control_body_statements(tree, nested_if)
    nested_assignment = nested_statements.find(&.kind.multi_assign?).not_nil!
    multi_assignment_control_body_assert_assignment!(tree, nested_assignment, "left, right = right, left", ["left", "right"])
    nested_rhs = nested_assignment.children[2..].map { |ref| tree.resolve(ref) }
    nested_rhs.map(&.name).should eq(["right", "left"])
    extra_read = nested_statements.find(&.kind.var?).not_nil!
    extra_read.name.should eq("extra")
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

  it "admits a local MultiAssign in a nested nominal method CallBlock" do
    scalar_source = <<-CRYSTAL
      class ControlBodyNestedCallBlockProbe
        def run
          @receiver.each() do |atom|
            atom.interpolation_ranges.each() do |child|
              child_start = child
            end
          end
          {child_start, child_end}
          0
        end
      end
    CRYSTAL
    scalar_result = multi_assignment_control_body_parse(scalar_source, "nested-call-block-scalar-donor")
    scalar_result.status.should eq(AdamasV2::ParseStatus::Complete), scalar_result.issue.try(&.message)
    scalar_result.issue.should be_nil
    scalar_result.tree.not_nil!.nodes.count(&.kind.call_with_block?).should eq(2)

    source = <<-CRYSTAL
      class ControlBodyNestedCallBlockProbe
        def run
          @receiver.each() do |atom|
            atom.interpolation_ranges.each() do |child|
              child_start, child_end = child
              local_slot, @slot, _ = child, child, child
            end
          end
          {child_start, child_end, local_slot}
          0
        end
      end
    CRYSTAL
    tree = multi_assignment_control_body_complete!(source, "nested-call-block-multi-assignment")
    tree.nodes.count(&.kind.call_with_block?).should eq(2)
    assignment = tree.nodes.find do |node|
      node.kind.multi_assign? && multi_assignment_control_body_text(tree, node) == "child_start, child_end = child"
    end.not_nil!
    multi_assignment_control_body_assert_assignment!(
      tree,
      assignment,
      "child_start, child_end = child",
      ["child_start", "child_end"],
    )
    later_reads = tree.nodes.select do |node|
      node.kind.call? && node.name.in?("child_start", "child_end", "local_slot") && node.span.start_byte > assignment.span.end_byte
    end.sort_by(&.span.start_byte)
    later_reads.map(&.name).should eq(["child_start", "child_end", "local_slot"])
    mixed_assignment = tree.nodes.find do |node|
      node.kind.multi_assign? && multi_assignment_control_body_text(tree, node) == "local_slot, @slot, _ = child, child, child"
    end.not_nil!
    mixed_targets = mixed_assignment.children.first(3).map { |ref| tree.resolve(ref) }
    mixed_targets.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Var,
      AdamasV2::SyntaxNodeKind::InstanceVariable,
      AdamasV2::SyntaxNodeKind::DiscardTarget,
    ])
    mixed_targets.map(&.name).should eq(["local_slot", "@slot", nil])
    multi_assignment_control_body_direct_member?(tree, mixed_assignment).should be_true
  end

  it "admits a nested local assignment inside an admitted method CallBlock" do
    admitted_block_source = "class ControlBodyMembershipProbe\n  def run(flag : Bool) : Int32\n    @receiver.work() do\n      if flag\n        left = 11\n      end\n    end\n    0\n  end\nend\n"
    admitted_block = multi_assignment_control_body_parse(admitted_block_source, "method-call-block-control-donor")
    admitted_block.status.should eq(AdamasV2::ParseStatus::Complete), admitted_block.issue.try(&.message)
    admitted_block.tree.not_nil!.nodes.any?(&.kind.call_with_block?).should be_true

    source = "class ControlBodyMembershipProbe\n  def run(flag : Bool) : Int32\n    @receiver.work() do\n      if flag\n        left, right = 11, 12\n      end\n    end\n    0\n  end\nend\n"
    tree = multi_assignment_control_body_complete!(source, "method-call-block-nested-if")
    assignment = tree.nodes.find do |node|
      node.kind.multi_assign? && multi_assignment_control_body_text(tree, node) == "left, right = 11, 12"
    end.not_nil!
    multi_assignment_control_body_assert_assignment!(tree, assignment, "left, right = 11, 12", ["left", "right"])
  end

  it "keeps call-block bodies source-owned in RHS and call-argument wrappers" do
    source = <<-CRYSTAL
      class ControlBodyBlockExpressionProbe
        def run(values)
          captured = 7
          result = values.map do |value|
            left, right = captured, value + 1
            {left, right}
          end
          consume(values.map { |value|
            arg_left, arg_right = captured, value + 1
            {arg_left, arg_right}
          })
          {left, right}
        end
      end
    CRYSTAL
    tree = multi_assignment_control_body_complete!(source, "method-call-block-expression-wrappers")
    call_blocks = tree.nodes.select(&.kind.call_with_block?)
    call_blocks.size.should eq(2)
    call_blocks.each do |call_block|
      multi_assignment_control_body_direct_member?(tree, call_block).should be_false
    end

    assignments = tree.nodes.select(&.kind.multi_assign?).sort_by(&.span.start_byte)
    assignments.size.should eq(2)
    expected = [
      {"left, right = captured, value + 1", ["left", "right"]},
      {"arg_left, arg_right = captured, value + 1", ["arg_left", "arg_right"]},
    ]
    assignments.each_with_index do |assignment, index|
      source_text, target_names = expected[index]
      multi_assignment_control_body_assert_assignment!(tree, assignment, source_text, target_names)
      rhs = assignment.children[assignment.multi_assignment_layout.not_nil!.target_count..].map { |ref| tree.resolve(ref) }
      rhs.first.kind.var?.should be_true
      rhs.first.name.should eq("captured")
    end

    post_wrapper_reads = tree.nodes.select do |node|
      node.kind.call? && node.name.in?("left", "right") &&
        node.span.start_byte > assignments.first.span.end_byte
    end.sort_by(&.span.start_byte)
    post_wrapper_reads.map(&.name).should eq(["left", "right"])
  end

  it "admits direct and nested Case-arm MultiAssign in receiver method bodies" do
    source = <<-CRYSTAL
      class ControlBodyCaseReceiverProbe
        private def self.run(flag : Bool)
          case flag
          when true
            when_left, when_right = when_left, when_right
            if flag
              nested_when_left, nested_when_right = nested_when_left, nested_when_right
              true
            end
          else
            else_left, else_right = else_left, else_right
            if flag
              nested_else_left, nested_else_right = nested_else_left, nested_else_right
              true
            end
          end
          when_left
          when_right
        end
      end
      CRYSTAL
    tree = multi_assignment_control_body_complete!(source, "receiver-method-case-arms")

    {
      {"when_left, when_right = when_left, when_right", ["when_left", "when_right"]},
      {"nested_when_left, nested_when_right = nested_when_left, nested_when_right", ["nested_when_left", "nested_when_right"]},
      {"else_left, else_right = else_left, else_right", ["else_left", "else_right"]},
      {"nested_else_left, nested_else_right = nested_else_left, nested_else_right", ["nested_else_left", "nested_else_right"]},
    }.each do |assignment_source, targets|
      assignment = tree.nodes.find do |node|
        node.kind.multi_assign? && multi_assignment_control_body_text(tree, node) == assignment_source
      end.not_nil!
      multi_assignment_control_body_assert_assignment!(tree, assignment, assignment_source, targets)
    end

    fresh_assignment = tree.nodes.find do |node|
      node.kind.multi_assign? && multi_assignment_control_body_text(tree, node) == "when_left, when_right = when_left, when_right"
    end.not_nil!
    layout = fresh_assignment.multi_assignment_layout.not_nil!
    values = fresh_assignment.children[layout.target_count..].map { |ref| tree.resolve(ref) }
    values.size.should eq(2)
    values[0].kind.call?.should be_true
    values[0].name.should eq("when_left")
    values[1].kind.var?.should be_true
    values[1].name.should eq("when_right")

    {"when_left", "when_right"}.each do |name|
      reads_after_case_assignment = tree.nodes.select do |node|
        node.kind.var? && node.name == name && node.span.start_byte > fresh_assignment.span.end_byte
      end
      reads_after_case_assignment.size.should eq(1)
      reads_after_case_assignment.first.name.should eq(name)
    end
  end

  it "admits Case-arm MultiAssign when Case is used as an expression value" do
    source = <<-CRYSTAL
      class ControlBodyCaseValueReceiverProbe
        private def self.run(flag : Bool)
          consume(
            case flag
            when true
              call_left, call_right = call_left, call_right
              if flag
                nested_call_left, nested_call_right = nested_call_left, nested_call_right
                0
              end
            else
              else_call_left, else_call_right = else_call_left, else_call_right
            end
          )
          value = case flag
            when true
              if flag
                nested_rhs_left, nested_rhs_right = nested_rhs_left, nested_rhs_right
                1
              else
                2
              end
            else
              else_rhs_left, else_rhs_right = else_rhs_left, else_rhs_right
              3
            end
          value
        end
      end
      CRYSTAL
    tree = multi_assignment_control_body_complete!(source, "receiver-method-case-expression-values")

    {
      {"call_left, call_right = call_left, call_right", ["call_left", "call_right"]},
      {"nested_call_left, nested_call_right = nested_call_left, nested_call_right", ["nested_call_left", "nested_call_right"]},
      {"else_call_left, else_call_right = else_call_left, else_call_right", ["else_call_left", "else_call_right"]},
      {"nested_rhs_left, nested_rhs_right = nested_rhs_left, nested_rhs_right", ["nested_rhs_left", "nested_rhs_right"]},
      {"else_rhs_left, else_rhs_right = else_rhs_left, else_rhs_right", ["else_rhs_left", "else_rhs_right"]},
    }.each do |assignment_source, targets|
      assignment = tree.nodes.find do |node|
        node.kind.multi_assign? && multi_assignment_control_body_text(tree, node) == assignment_source
      end.not_nil!
      multi_assignment_control_body_assert_assignment!(tree, assignment, assignment_source, targets)
    end
  end

  it "keeps Case-arm MultiAssign unsupported in typed root FunctionDef bodies" do
    scalar = <<-CRYSTAL
      def run(flag : Bool) : Bool
        case flag
        when true
          true
        else
          false
        end
      end
      CRYSTAL
    tree = multi_assignment_control_body_complete!(scalar, "typed-function-case-scalar-donor")
    tree.nodes.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::FunctionDef }.should be_true

    guarded = scalar.sub(
      "    true\n  else",
      "    left, right = 1, 2\n    true\n  else"
    )
    guarded.should_not eq(scalar)
    multi_assignment_control_body_unsupported!(guarded, "typed-function-case-multi-assignment")
  end

  it "keeps nested CallBlock MultiAssign unsupported in root FunctionDef bodies" do
    scalar = <<-CRYSTAL
      def run(values : Array(Int32)) : Int32
        values.each do |value|
          local = value
        end
        0
      end
    CRYSTAL
    donor = multi_assignment_control_body_complete!(scalar, "typed-function-call-block-scalar-donor")
    donor.nodes.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::FunctionDef }.should be_true
    donor.nodes.any?(&.kind.call_with_block?).should be_true

    guarded = scalar.sub("local = value", "left, right = value, value")
    guarded.should_not eq(scalar)
    multi_assignment_control_body_unsupported!(guarded, "typed-function-call-block-multi-assignment")
  end

  it "admits Case-arm MultiAssign inside an admitted method CallBlock" do
    scalar = <<-CRYSTAL
      class ControlBodyCaseCallBlockProbe
        def run(flag : Bool) : Int32
          @receiver.work() do
            case flag
            when true
              work
            else
              0
            end
          end
          0
        end
      end
      CRYSTAL
    donor = multi_assignment_control_body_complete!(scalar, "case-call-block-scalar-donor")
    donor.nodes.any?(&.kind.call_with_block?).should be_true

    work_line = scalar.lines.find { |line| line.strip == "work" }.not_nil!
    admitted = scalar.sub(work_line, work_line.sub("work", "left, right = 1, 2"))
    admitted.should_not eq(scalar)
    tree = multi_assignment_control_body_complete!(admitted, "case-call-block-multi-assignment")
    assignment = tree.nodes.find do |node|
      node.kind.multi_assign? && multi_assignment_control_body_text(tree, node) == "left, right = 1, 2"
    end.not_nil!
    multi_assignment_control_body_assert_assignment!(tree, assignment, "left, right = 1, 2", ["left", "right"])
  end

  it "keeps comma-separated Case subject syntax unsupported" do
    subject_source = <<-CRYSTAL
      class ControlBodyCaseExpressionSlotProbe
        private def self.run
          case left, right = 1, 2
          when true
            0
          end
        end
      end
      CRYSTAL

    multi_assignment_control_body_unsupported!(subject_source, "case-subject-comma-syntax")
  end

  it "keeps WhenHeader condition expressions ordered and out of statement membership" do
    source = <<-CRYSTAL
      class ControlBodyCaseExpressionSlotProbe
        private def self.run
          case true
          when left, right = 1, 2
            0
          end
        end
      end
      CRYSTAL

    tree = multi_assignment_control_body_complete!(source, "case-when-header-scalar-assignment-condition")
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    case_node.children.size.should eq(2)
    arm = tree.resolve(case_node.children[1])
    arm.kind.when_arm?.should be_true
    header = tree.resolve(arm.children[0])
    header.kind.when_header?.should be_true
    header.children.size.should eq(3)

    conditions = header.children.map { |ref| tree.resolve(ref) }
    conditions.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Call,
      AdamasV2::SyntaxNodeKind::Assign,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
    ])
    conditions[0].name.should eq("left")
    assignment = conditions[1]
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children[0])
    target.kind.var?.should be_true
    target.name.should eq("right")
    tree.resolve(assignment.children[1]).value.should eq("1")
    conditions[2].value.should eq("2")
    conditions.each do |condition|
      multi_assignment_control_body_direct_member?(tree, condition).should be_false
    end
  end

  it "admits a rescue-arm multi-assignment body under its ordered handler" do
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
    tree = multi_assignment_control_body_complete!(multi_assignment, "rescue-arm-local-multi-assignment")
    handler = tree.nodes.find(&.kind.exception_handler?).not_nil!
    handler.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["Call", "RescueArm"])
    header_span = handler.header_span.not_nil!
    header_span.validate_for!(tree.revision)
    String.new(tree.revision.bytes[header_span.start_byte.to_i...header_span.end_byte.to_i]).should eq("begin")
    end_span = handler.end_span.not_nil!
    end_span.validate_for!(tree.revision)
    String.new(tree.revision.bytes[end_span.start_byte.to_i...end_span.end_byte.to_i]).should eq("end")

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.kind.to_s.should eq("MethodBody")
    method_body.children.should eq([handler.ref])

    rescue_arm = tree.resolve(handler.children.last)
    rescue_arm.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["RescueTypeList", "MultiAssign"])
    types = tree.resolve(rescue_arm.children.first)
    types.children.map { |ref| multi_assignment_control_body_text(tree, tree.resolve(ref)) }.should eq(["Fault"])
    rescue_body = tree.resolve(rescue_arm.children.last)
    multi_assignment_control_body_assert_assignment!(tree, rescue_body, "left, right = 1, 2", ["left", "right"])
  end

  it "admits a protected Begin multi-assignment body under its handler" do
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
    tree = multi_assignment_control_body_complete!(multi_assignment, "begin-protected-local-multi-assignment")
    handler = tree.nodes.find(&.kind.exception_handler?).not_nil!
    handler.children.map { |ref| tree.resolve(ref).kind.to_s }.should eq(["MultiAssign", "ExceptionEnsureArm"])
    header_span = handler.header_span.not_nil!
    header_span.validate_for!(tree.revision)
    String.new(tree.revision.bytes[header_span.start_byte.to_i...header_span.end_byte.to_i]).should eq("begin")
    end_span = handler.end_span.not_nil!
    end_span.validate_for!(tree.revision)
    String.new(tree.revision.bytes[end_span.start_byte.to_i...end_span.end_byte.to_i]).should eq("end")

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.kind.to_s.should eq("MethodBody")
    method_body.children.should eq([handler.ref])

    protected_body = tree.resolve(handler.children.first)
    multi_assignment_control_body_assert_assignment!(tree, protected_body, "left, right = 1, 2", ["left", "right"])
    ensure_arm = tree.resolve(handler.children.last)
    ensure_arm.children.size.should eq(1)
    ensure_body = tree.resolve(ensure_arm.children.first)
    ensure_body.kind.call?.should be_true
    multi_assignment_control_body_text(tree, ensure_body).should eq("cleanup")
  end
end
