require "../spec_helper"

private def case_assignment_rhs_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-assignment-rhs-#{label}", "mem://case-assignment-rhs/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def case_assignment_rhs_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def case_assignment_rhs_contains?(tree : AdamasV2::SyntaxTree, root : AdamasV2::NodeRef, target : AdamasV2::NodeRef) : Bool
  return true if root == target

  tree.resolve(root).children.any? { |child| case_assignment_rhs_contains?(tree, child, target) }
end

private def case_assignment_rhs_has_case?(tree : AdamasV2::SyntaxTree, root : AdamasV2::NodeRef) : Bool
  node = tree.resolve(root)
  node.kind.case? || node.children.any? { |child| case_assignment_rhs_has_case?(tree, child) }
end

private def case_assignment_rhs_rebase_with_source(
  tree : AdamasV2::SyntaxTree,
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::ArenaId, AdamasV2::NodeRef, Array(AdamasV2::SyntaxNode)}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-assignment-rhs-forged-#{label}", "mem://case-assignment-rhs-forged/#{label}", "root"),
    source.to_slice
  )
  arena = AdamasV2::ArenaId.create(revision, "case-assignment-rhs-forged-#{label}")
  old_nodes = tree.nodes
  refs = old_nodes.map_with_index { |_, index| AdamasV2::NodeRef.new(arena, index.to_i64) }
  span_for = ->(span : AdamasV2::SourceSpan) {
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  }

  nodes = old_nodes.map_with_index do |node, index|
    children = node.children.map { |child| refs[child.index.to_i32] }
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, span_for.call(parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      refs[index],
      node.kind,
      span_for.call(node.span),
      node.name,
      node.value,
      children,
      node.call_form,
      node.name_span.try { |span| span_for.call(span) },
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      node.end_span.try { |span| span_for.call(span) },
      node.integer_literal,
      parameters,
      node.header_span.try { |span| span_for.call(span) }
    )
  end

  {revision, arena, refs[tree.root.index.to_i32], nodes}
end

private def case_assignment_rhs_assignment(tree : AdamasV2::SyntaxTree, target_name : String = "item") : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    next false unless node.kind.assign? && node.children.size == 2

    target = tree.resolve(node.children.first)
    target.kind.var? && target.name == target_name && case_assignment_rhs_has_case?(tree, node.children.last)
  end.not_nil!
end

private def case_assignment_rhs_case_assignment(
  target_name : String,
  assignment_indent : String,
  arm_indent : String,
  result_indent : String,
) : String
  [
    "#{assignment_indent}#{target_name} = case 1",
    "#{arm_indent}when 1",
    "#{result_indent}10",
    "#{arm_indent}else",
    "#{result_indent}20",
    "#{assignment_indent}end",
  ].join("\n")
end

private def case_assignment_rhs_refusal(source : String, label : String) : AdamasV2::ParseResult
  result = case_assignment_rhs_parse(source, label)
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
  result.tree.should be_nil
  result.root.should be_nil
  result.issue.should_not be_nil
  result
end

private def case_assignment_rhs_not_complete(source : String, label : String) : AdamasV2::ParseResult
  result = case_assignment_rhs_parse(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
  result.tree.should be_nil, label
  result.root.should be_nil, label
  result.issue.should_not be_nil, label
  result
end

describe "expression-valued Case on a local assignment RHS" do
  it "parses the scanner's assigned Case inside its direct-self callback owner" do
    source = <<-CRYSTAL
      class ScannerCaseAssignmentRhsProbe
        def self.from_scan_checkpoint(candidates : Candidates) : Items
          items = candidates
          candidates.each_with_index do |candidate, index|
            item = case candidate.value
            when .token?
              candidate.token
            else
              raise ArgumentError.new("unknown candidate")
            end
            items << item
          end
        end
      end
      CRYSTAL

    result = case_assignment_rhs_parse(source, "scanner-callback")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    assignment = case_assignment_rhs_assignment(tree)
    target = tree.resolve(assignment.children.first)
    case_node = tree.resolve(assignment.children.last)
    target.name.should eq("item")
    case_assignment_rhs_text(result.revision, assignment.span).should start_with("item = case candidate.value")
    case_node.kind.case?.should be_true
    case_node.children.size.should eq(3)
    case_assignment_rhs_text(result.revision, case_node.span).should start_with("case candidate.value")
    case_assignment_rhs_text(result.revision, case_node.end_span.not_nil!).should eq("end")

    subject = tree.resolve(case_node.children.first)
    subject.kind.call?.should be_true
    subject.name.should eq("value")

    when_arm = tree.resolve(case_node.children[1])
    when_arm.kind.when_arm?.should be_true
    when_header = tree.resolve(when_arm.children.first)
    when_header.kind.when_header?.should be_true
    implicit_predicate = tree.nodes.find do |node|
      node.kind.call? && node.name == "token?" && node.children.any? do |child|
        tree.resolve(child).kind.when_implicit_receiver?
      end
    end.not_nil!
    implicit_receiver = tree.resolve(implicit_predicate.children.first)
    implicit_receiver.kind.when_implicit_receiver?.should be_true
    expected_dot = source.index(".token?").not_nil!.to_i64
    implicit_receiver.span.start_byte.should eq(expected_dot)
    implicit_receiver.span.end_byte.should eq(expected_dot)
    source.byte_slice(expected_dot.to_i32, 1).should eq(".")

    else_arm = tree.resolve(case_node.children.last)
    else_arm.kind.else_arm?.should be_true
    fallback = tree.resolve(else_arm.children.first)
    fallback.kind.call?.should be_true
    fallback.name.should eq("raise")

    callback_block = tree.nodes.find do |node|
      node.kind.block? && case_assignment_rhs_contains?(tree, node.ref, assignment.ref)
    end.not_nil!
    callback_block.block_parameters.map(&.name).should eq(["candidate", "index"])
    wrapper = tree.nodes.find do |node|
      node.kind.call_with_block? && node.children.size == 2 && node.children.last == callback_block.ref
    end.not_nil!
    callback = tree.resolve(wrapper.children.first)
    callback.name.should eq("each_with_index")

    following_push = tree.nodes.find do |node|
      node.kind.call? && node.name == "<<" && node.span.start_byte > assignment.span.end_byte
    end.not_nil!
    following_push.children.any? do |child|
      value = tree.resolve(child)
      value.kind.var? && value.name == "item"
    end.should be_true
  end

  it "owns Case-valued assignments in the existing control, loop, arm, and implicit-block bodies" do
    fixtures = {
      {"if-control", "if-control", "if_item"},
      {"unless-control", "unless-control", "unless_item"},
      {"while-body", "while-body", "while_item"},
      {"case-arm", "case-arm", "arm_item"},
      {"implicit-block", "implicit-block", "block_item"},
    }

    fixtures.each do |label, owner, target_name|
      body = case_assignment_rhs_case_assignment(target_name, "      ", "        ", "          ")
      source = case owner
               when "if-control"
                 "class CaseAssignmentBodySlotsProbe\n  def run(flag : Bool) : Int32\n    if flag\n#{body}\n    end\n  end\nend\n"
               when "unless-control"
                 "class CaseAssignmentBodySlotsProbe\n  def run(flag : Bool) : Int32\n    unless flag\n#{body}\n    end\n  end\nend\n"
               when "while-body"
                 "class CaseAssignmentBodySlotsProbe\n  def run : Int32\n    while true\n#{body}\n    end\n  end\nend\n"
               when "case-arm"
                 "class CaseAssignmentBodySlotsProbe\n  def run : Int32\n    case true\n    when true\n#{body}\n    else\n      0\n    end\n  end\nend\n"
               else
                 "class CaseAssignmentBodySlotsProbe\n  def run : Int32\n    work do\n#{body}\n    end\n    0\n  end\nend\n"
               end
      result = case_assignment_rhs_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      assignment = case_assignment_rhs_assignment(tree, target_name)
      target = tree.resolve(assignment.children.first)
      value = tree.resolve(assignment.children.last)
      target.kind.var?.should be_true
      target.name.should eq(target_name)
      value.kind.case?.should be_true
      case_assignment_rhs_text(result.revision, assignment.span).should start_with("#{target_name} = case 1")

      parent = tree.nodes.find { |node| node.children.includes?(assignment.ref) }.not_nil!
      case owner
      when "if-control"
        parent.kind.if?.should be_true
        parent.children[1].should eq(assignment.ref)
      when "unless-control"
        parent.kind.unless?.should be_true
        parent.children[1].should eq(assignment.ref)
      when "while-body"
        parent.kind.while?.should be_true
        parent.children[1].should eq(assignment.ref)
      when "case-arm"
        parent.kind.when_body?.should be_true
        parent.children.should contain(assignment.ref)
      else
        parent.kind.block?.should be_true
        wrapper = tree.nodes.find do |node|
          node.kind.call_with_block? && node.children.size == 2 && node.children.last == parent.ref
        end.not_nil!
        implicit_call = tree.resolve(wrapper.children.first)
        implicit_call.kind.call?.should be_true
        implicit_call.call_form.should eq(AdamasV2::CallForm::Implicit)
        implicit_call.children.should be_empty
      end
    end
  end

  it "accepts a prebound target read by the Case subject in an ordinary method" do
    source = <<-CRYSTAL
      class ScannerCaseAssignmentRhsProbe
        def run(value : Int32) : Int32
          value = case value
          when 0
            1
          else
            value
          end
          value
        end
      end
      CRYSTAL

    result = case_assignment_rhs_parse(source, "prebound-target")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = case_assignment_rhs_assignment(tree, "value")
    subject = tree.resolve(tree.resolve(assignment.children.last).children.first)
    subject.kind.var?.should be_true
    subject.name.should eq("value")
    case_assignment_rhs_text(result.revision, subject.span).should eq("value")
  end

  it "rejects a fresh assignment target read from its own Case value" do
    source = <<-CRYSTAL
      class CaseAssignmentProbe
        def run : Int32
          value = case value
          when 0
            1
          else
            2
          end
        end
      end
      CRYSTAL

    result = case_assignment_rhs_parse(source, "fresh-self-initialization")
    result.status.should eq(AdamasV2::ParseStatus::Rejected), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
  end

  it "admits a Case-valued assignment in an If condition and a call argument" do
    {
      {"if-condition", "if (item = case candidate.event_kind\nwhen 0\n1\nelse\n2\nend)\n  item\nend"},
      {"call-argument", "consume(item = case candidate.event_kind\nwhen 0\n1\nelse\n2\nend)"},
    }.each do |label, statement|
      source = "class CaseAssignmentProbe\n  def self.run(candidate : Candidate) : Int32\n    #{statement.gsub("\n", "\n    ")}\n  end\nend\n"
      result = case_assignment_rhs_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.issue.should be_nil
      tree = result.tree.not_nil!
      assignment = case_assignment_rhs_assignment(tree)
      target = tree.resolve(assignment.children.first)
      value = tree.resolve(assignment.children.last)
      target.kind.var?.should be_true
      target.name.should eq("item")
      value.kind.case?.should be_true
      case_assignment_rhs_text(result.revision, assignment.span).should start_with("item = case candidate.event_kind")

      if label == "if-condition"
        control = tree.nodes.find(&.kind.if?).not_nil!
        condition = tree.resolve(control.children.first)
        condition.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
        condition.children.should eq([assignment.ref])
        condition.end_span.should be_nil
        condition_text = case_assignment_rhs_text(result.revision, condition.span)
        condition_text.should start_with("(")
        condition_text.should end_with(")")
        condition_assignment = tree.resolve(condition.children.first)
        condition_assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
        condition_assignment.ref.should eq(assignment.ref)
        case_assignment_rhs_text(result.revision, condition_assignment.span).should start_with("item = case candidate.event_kind")
        case_assignment_rhs_text(result.revision, condition_assignment.span).should end_with("end")
      else
        call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
        call.children.should contain(assignment.ref)
      end
    end
  end

  it "parses a Case as the typed local initializer value" do
    case_value = "case flag\nwhen true\n1\nelse\n2\nend"
    source = "class CaseAssignmentBoundaryProbe\n  def run(flag : Bool) : Int32\n    item : Int32 = #{case_value.gsub("\n", "\n    ")}\n  end\nend\n"
    result = case_assignment_rhs_parse(source, "typed-local-initializer")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    declaration = tree.nodes.find(&.kind.typed_local_declaration?).not_nil!
    declaration.children.size.should eq(3)
    target, type, initializer = declaration.children.map { |reference| tree.resolve(reference) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("item")
    type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    initializer.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    case_text = case_assignment_rhs_text(result.revision, initializer.span)
    case_text.should start_with("case flag")
    case_text.should end_with("end")
    declaration_text = case_assignment_rhs_text(result.revision, declaration.span)
    declaration_text.should start_with("item : Int32 = case flag")
    declaration_text.should end_with("end")
  end

  it "admits a Case assignment in a Proc body with its source-owned target and capture" do
    case_value = "case flag\nwhen true\n1\nelse\n2\nend"
    case_source = case_value.gsub("\n", "\n    ")
    source = "class CaseAssignmentBoundaryProbe\n  def run(flag : Bool) : Int32\n    callback = -> { item = #{case_source} }\n  end\nend\n"
    result = case_assignment_rhs_parse(source, "proc-body")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    proc_literal = tree.nodes.find(&.kind.proc_literal?).not_nil!
    body = tree.resolve(proc_literal.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::ProcLiteralBody)
    body.children.size.should eq(1)
    assignment = tree.resolve(body.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)

    target, value = assignment.children.map { |reference| tree.resolve(reference) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("item")
    item_start = source.index("item = case flag").not_nil!.to_i64
    target.span.start_byte.should eq(item_start)
    target.span.end_byte.should eq(item_start + "item".bytesize.to_i64)
    case_assignment_rhs_text(result.revision, target.span).should eq("item")

    value.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    case_start = source.index(case_source).not_nil!.to_i64
    case_end_start = source.index("end }").not_nil!.to_i64
    value.span.start_byte.should eq(case_start)
    value.span.end_byte.should eq(case_end_start + "end".bytesize.to_i64)
    case_assignment_rhs_text(result.revision, value.span).should eq(case_source)
    ending = value.end_span.not_nil!
    ending.start_byte.should eq(case_end_start)
    ending.end_byte.should eq(case_end_start + "end".bytesize.to_i64)
    case_assignment_rhs_text(result.revision, ending).should eq("end")

    subject = tree.resolve(value.children.first)
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    subject.name.should eq("flag")
    case_assignment_rhs_text(result.revision, subject.span).should eq("flag")
  end

  it "admits an unparenthesized Case assignment as a While condition" do
    case_value = "case flag\nwhen true\n1\nelse\n2\nend"
    source = "class CaseAssignmentBoundaryProbe\n  def run(flag : Bool) : Int32\n    while item = #{case_value.gsub("\n", "\n    ")}\n      break\n    end\n  end\nend\n"
    result = case_assignment_rhs_parse(source, "while-condition")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    loop_node = tree.nodes.find(&.kind.while?).not_nil!
    condition, body = loop_node.children.map { |ref| tree.resolve(ref) }
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment = case_assignment_rhs_assignment(tree)
    condition.ref.should eq(assignment.ref)
    target, value = condition.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("item")
    case_assignment_rhs_text(result.revision, target.span).should eq("item")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    case_assignment_rhs_text(result.revision, value.span).should start_with("case flag")
    case_assignment_rhs_text(result.revision, value.end_span.not_nil!).should eq("end")
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Break)
    case_assignment_rhs_text(result.revision, loop_node.span).should start_with("while item = case flag")
    case_assignment_rhs_text(result.revision, loop_node.span).should end_with("end")
  end

  it "admits an unparenthesized Case assignment as a Case subject" do
    case_value = "case flag\nwhen true\n1\nelse\n2\nend"
    source = "class CaseAssignmentBoundaryProbe\n  def run(flag : Bool) : Int32\n    case item = #{case_value.gsub("\n", "\n    ")}\n    when 1\n      2\n    else\n      3\n    end\n  end\nend\n"
    result = case_assignment_rhs_parse(source, "case-subject")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    assignment = case_assignment_rhs_assignment(tree)
    outer_case = tree.nodes.find { |node| node.kind.case? && node.children.first == assignment.ref }.not_nil!
    outer_case.children.first.should eq(assignment.ref)
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("item")
    case_assignment_rhs_text(result.revision, target.span).should eq("item")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    case_assignment_rhs_text(result.revision, value.span).should start_with("case flag")
    case_assignment_rhs_text(result.revision, value.end_span.not_nil!).should eq("end")
    case_assignment_rhs_text(result.revision, outer_case.span).should start_with("case item = case flag")
    case_assignment_rhs_text(result.revision, outer_case.end_span.not_nil!).should eq("end")
  end

  it "admits a top-level Case assignment as the source root" do
    case_value = "case flag\nwhen true\n1\nelse\n2\nend"
    source = "item = #{case_value}\n"
    result = case_assignment_rhs_parse(source, "top-level-assignment")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    assignment = tree.resolve(tree.root)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.ref.should eq(case_assignment_rhs_assignment(tree).ref)
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("item")
    case_assignment_rhs_text(result.revision, target.span).should eq("item")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    case_assignment_rhs_text(result.revision, assignment.span).should start_with("item = case flag")
    case_assignment_rhs_text(result.revision, value.span).should start_with("case flag")
    case_assignment_rhs_text(result.revision, value.end_span.not_nil!).should eq("end")
  end

  it "admits a parenthesized Case as an ordinary operator operand" do
    case_value = "case flag\nwhen true\n1\nelse\n2\nend"
    source = "class CaseAssignmentBoundaryProbe\n  def run(flag : Bool) : Int32\n    item = 1 + (#{case_value})\n  end\nend\n"
    result = case_assignment_rhs_parse(source, "operator-operand")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    assignment = case_assignment_rhs_assignment(tree)
    tree.resolve(assignment.children.first).name.should eq("item")
    operator = tree.resolve(assignment.children.last)
    operator.kind.call?.should be_true
    operator.name.should eq("+")
    operator.children.size.should eq(2)
    tree.resolve(operator.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    parenthesized_case = tree.resolve(operator.children.last)
    parenthesized_case.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    parenthesized_case.children.size.should eq(1)
    parenthesized_case.end_span.should be_nil
    case_assignment_rhs_text(result.revision, parenthesized_case.span).should eq("(#{case_value})")
    case_node = tree.resolve(parenthesized_case.children.first)
    case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    case_assignment_rhs_text(result.revision, operator.span).should start_with("1 + (case flag")
    case_assignment_rhs_text(result.revision, operator.span).should end_with(")")
    case_assignment_rhs_text(result.revision, case_node.span).should start_with("case flag")
    case_assignment_rhs_text(result.revision, case_node.end_span.not_nil!).should eq("end")
  end

  it "admits a parenthesized Case as a local assignment value" do
    source = "class CaseAssignmentBoundaryProbe\n  def run(flag : Bool) : Int32\n    item = (case flag\n    when true\n    1\n    else\n    2\n    end)\n  end\nend\n"
    result = case_assignment_rhs_parse(source, "parenthesized-value")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && case_assignment_rhs_text(result.revision, node.span).starts_with?("item = (case flag")
    end.not_nil!
    target = tree.resolve(assignment.children.first)
    value = tree.resolve(assignment.children.last)
    target.kind.var?.should be_true
    target.name.should eq("item")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    value.children.size.should eq(1)
    value.end_span.should be_nil
    case_assignment_rhs_text(result.revision, value.span).should eq("(case flag\n    when true\n    1\n    else\n    2\n    end)")
    case_node = tree.resolve(value.children.first)
    case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    case_assignment_rhs_text(result.revision, assignment.span).should start_with("item = (case flag")
    case_assignment_rhs_text(result.revision, case_node.span).should start_with("case flag")
    case_assignment_rhs_text(result.revision, case_node.end_span.not_nil!).should eq("end")
  end

  it "admits a standalone Case in a callback body" do
    source = <<-CRYSTAL
      class CaseAssignmentProbe
        def self.from_scan_checkpoint(candidates : Candidates) : Items
          items = candidates
          candidates.each do |candidate|
            case candidate.value
            when .token?
              candidate.token
            else
              raise ArgumentError.new("unknown candidate")
            end
          end
        end
      end
      CRYSTAL

    result = case_assignment_rhs_parse(source, "standalone-callback-case")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil
    tree = result.tree.not_nil!
    tree.nodes.count(&.kind.case?).should eq(1)
    block = tree.nodes.find do |node|
      next false unless node.kind.call_with_block? && node.children.size == 2
      tree.resolve(node.children.first).name == "each"
    end.not_nil!
    body = tree.resolve(block.children.last)
    body.kind.block?.should be_true
    body.children.size.should eq(1)
    statements = tree.resolve(body.children.first)
    case_node = if statements.kind.expressions?
                  statements.children.size.should eq(1)
                  tree.resolve(statements.children.first)
                else
                  statements
                end
    case_node.kind.case?.should be_true
    case_assignment_rhs_text(result.revision, case_node.span).should start_with("case candidate.value")
  end

  it "accepts a same-source assignment tree with a line break before its Case value" do
    source = <<-CRYSTAL
      class CaseAssignmentProbe
        def run(flag : Bool) : Int32
          item = case flag
          when true
            1
          else
            2
          end
        end
      end
      CRYSTAL

    parsed = case_assignment_rhs_parse(source, "horizontal-assignment-value-gap")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    assignment = case_assignment_rhs_assignment(tree)
    assignment.kind.assign?.should be_true
    case_assignment_rhs_text(parsed.revision, assignment.span).should start_with("item = case flag")

    gap_start = source.index("= case").not_nil! + 1
    source.to_slice[gap_start].should eq(' '.ord.to_u8)
    changed_bytes = source.to_slice.dup
    changed_bytes[gap_start] = '\n'.ord.to_u8
    forged_source = String.new(changed_bytes)
    forged_source.bytesize.should eq(source.bytesize)
    forged_source[gap_start - 1, 3].should eq("=\nc")

    revision, arena, root, nodes = case_assignment_rhs_rebase_with_source(
      tree,
      forged_source,
      "line-break-after-assignment"
    )
    nodes.map(&.kind).should eq(tree.nodes.map(&.kind))
    nodes.map { |node| {node.span.start_byte, node.span.end_byte} }.should eq(
      tree.nodes.map { |node| {node.span.start_byte, node.span.end_byte} }
    )

    rebound = AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
    rebound_assignment = case_assignment_rhs_assignment(rebound)
    rebound_assignment.children.size.should eq(2)
    target = rebound.resolve(rebound_assignment.children.first)
    value = rebound.resolve(rebound_assignment.children.last)
    target.kind.var?.should be_true
    target.name.should eq("item")
    value.kind.case?.should be_true
    case_assignment_rhs_text(revision, rebound_assignment.span).should start_with("item =\ncase flag")
    case_assignment_rhs_text(revision, value.span).should start_with("case flag")
    {rebound_assignment.span.start_byte, rebound_assignment.span.end_byte}.should eq(
      {assignment.span.start_byte, assignment.span.end_byte}
    )
    original_value = tree.resolve(assignment.children.last)
    {value.span.start_byte, value.span.end_byte}.should eq(
      {original_value.span.start_byte, original_value.span.end_byte}
    )
    value.ref.index.should eq(assignment.children.last.index)
  end

  it "rejects a completed assignment tree whose value edge omits its source-owned Case" do
    source = <<-CRYSTAL
      class CaseAssignmentTreeEdgeProbe
        def run(flag : Bool) : Int32
          item = case flag
          when true
            1
          else
            2
          end
        end
      end
      CRYSTAL

    parsed = case_assignment_rhs_parse(source, "wrong-value-edge")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    assignment = case_assignment_rhs_assignment(tree)
    case_node = tree.resolve(assignment.children.last)
    subject_ref = case_node.children.first
    revision, arena, root, nodes = case_assignment_rhs_rebase_with_source(tree, source, "wrong-value-edge")

    assignment_index = assignment.ref.index.to_i32
    forged_nodes = nodes.dup
    original = forged_nodes[assignment_index]
    forged_nodes[assignment_index] = AdamasV2::SyntaxNode.new(
      original.ref,
      original.kind,
      original.span,
      original.name,
      original.value,
      [original.children.first, forged_nodes[subject_ref.index.to_i32].ref],
      original.call_form,
      original.name_span,
      original.path_is_absolute,
      original.is_struct,
      original.is_abstract,
      original.visibility,
      original.end_span,
      original.integer_literal,
      original.block_parameters,
      original.header_span
    )

    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, arena, root, forged_nodes)
    end
  end
end
