require "../spec_helper"
require "digest/sha256"

# Fixture sources are copied byte-for-byte from the bounded Pin packet. This spec
# checks their local hashes and parser trees without reading external receipts.

# Publication expectations retain local Case/When shape laws: Case children are
# subject-first, followed by ordered WhenArms and at most one final ElseArm;
# each WhenArm owns Header in slot 0 and Body in slot 1; source spans and `end`
# spans must match authored bytes. WhenImplicitReceiver remains bound to its
# root receiver Call in a WhenHeader condition. These are local shape/binding
# checks, not a claim that this constructor recognizes all Crystal source.
# The candidate matrix retires CaseParser's origin_slot-to-arm_slot admission
# route and CaseWhenOwnershipValidator#validate_statement_owner!'s recursive
# ultimate-owner corridor. It does not retire Case/When local shape laws or
# CallWithBlock's independently authenticated body edge, and it does not
# substitute a renamed allowed-parent list for the removed Case-specific route.
private CASE_RED_FIXTURE_ROOT = File.join(__DIR__, "fixtures", "common_case", "primary")
private CASE_RED_FIXTURES     = [
  {"01-nominal-method.cr", "fee0be218bc877ff07f7c75b58901be5e7f9357715ffc30c3aeace121e7e6d6c", "Pin AST", "Complete", 1},
  {"02-file-top-level.cr", "3fbaa2f08169545d1ef876106ed0f8457c6e8080def7bbdb4ffeb17e7937543d", "Pin AST", "Complete", 1},
  {"03-free-function.cr", "67c8ff33cb207bbe8dca1b75e37954aaa333948559a039ef35620d700cf76022", "Pin AST", "Complete", 1},
  {"04-each-do-body.cr", "9c875fd44c3119e878b887140de5cf848afdc3755a24319135e97891dbfdaa18", "Pin AST", "Complete", 1},
  {"05-if-body.cr", "cefa7f33c1370c938e9b9e47954e1c569a5d9323f4fb0a8f3cf382f2b5bb9389", "Pin AST", "Complete", 1},
  {"06-local-assignment-rhs.cr", "bfee8ec656a145c967a6d619e221d0bf45b68145961fff3e453eb35639f43e64", "Pin AST", "Complete", 1},
  {"07-direct-call-argument.cr", "1c853e2f5e19fe66d588eeb3bf81384f8644a650350099e2ae108fa0ed89db91", "Pin AST", "Complete", 1},
  {"08-nested-case-in-when-body.cr", "e5c94cbba7e22bd93e6420bccc42dafb762da319941d2559ecb23f6497e6a1f0", "Pin AST", "Complete", 2},
  {"09-inline-when-then.cr", "74ff6e1581fe99724882dabd367a071462f7f66d3ae456ee57d8167a4aca5462", "Pin AST", "Complete", 1},
  {"10-subjectless-case.cr", "942ac944a695bccca31ee5b04a6446d277752efe94d2252f22740d27b5388850", "Pin AST", "Unsupported", 0},
  {"11-in-pattern-form.cr", "ee1a43d47ea8d6f71ab9a2aaf4aaab7a09b7377992b11bb3c67454fd68b9d4cf", "Pin SyntaxError", "Unsupported", 0},
  {"12-missing-end.cr", "3f03de884b464b843f0d623677006c88e613d8ed77722ee27c7ce034dd6b6f0c", "Pin SyntaxError", "Tree-free refusal", 0},
]

private def case_red_parse(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-case-red", "mem://common-case-red/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def case_red_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def case_red_assert_node_order!(nodes : Array(AdamasV2::SyntaxNode), label : String) : Nil
  nodes.each_with_index do |node, index|
    next if index == nodes.size - 1
    nodes[index + 1].span.start_byte.should be >= node.span.end_byte, label
  end
end

private def case_red_assert_shape!(revision : AdamasV2::SourceRevision, tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode, label : String) : Nil
  node.kind.should eq(AdamasV2::SyntaxNodeKind::Case), label
  ending = node.end_span.not_nil!
  case_red_text(revision, ending).should eq("end"), label
  node.span.end_byte.should eq(ending.end_byte), label
  case_text = case_red_text(revision, node.span)
  case_text.starts_with?("case").should be_true, label
  case_text.ends_with?("end").should be_true, label

  children = node.children.map { |ref| tree.resolve(ref) }
  children.size.should be >= 2, label
  case_red_assert_node_order!(children, label)
  when_arms = children.select { |child| child.kind == AdamasV2::SyntaxNodeKind::WhenArm }
  else_arms = children.select { |child| child.kind == AdamasV2::SyntaxNodeKind::ElseArm }
  when_arms.size.should be > 0, label
  else_arms.size.should be <= 1, label
  if else_arm = else_arms.first?
    children.last.ref.should eq(else_arm.ref), label
  end

  children.skip(1).each do |arm_or_else|
    if arm_or_else.kind == AdamasV2::SyntaxNodeKind::WhenArm
      arm_children = arm_or_else.children.map { |ref| tree.resolve(ref) }
      arm_children.size.should eq(2), label
      header = arm_children[0]
      body = arm_children[1]
      header.kind.should eq(AdamasV2::SyntaxNodeKind::WhenHeader), label
      body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody), label
      header.span.start_byte.should eq(arm_or_else.span.start_byte), label
      body.span.end_byte.should eq(arm_or_else.span.end_byte), label
      case_red_text(revision, header.span).starts_with?("when").should be_true, label
      header.children.should_not be_empty, label
      body_nodes = body.children.map { |ref| tree.resolve(ref) }
      body_nodes.should_not be_empty, label
      case_red_assert_node_order!(body_nodes, label)
    else
      arm_or_else.kind.should eq(AdamasV2::SyntaxNodeKind::ElseArm), label
      keyword = arm_or_else.name_span.not_nil!
      case_red_text(revision, keyword).should eq("else"), label
      arm_or_else.children.should_not be_empty, label
      else_nodes = arm_or_else.children.map { |ref| tree.resolve(ref) }
      case_red_assert_node_order!(else_nodes, label)
    end
  end
end

private def case_red_assert_subject!(revision : AdamasV2::SourceRevision, tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode, kind : AdamasV2::SyntaxNodeKind, source_text : String, expected_name : String?, label : String) : Nil
  node.children.should_not be_empty, label
  subject = tree.resolve(node.children.first)
  subject.kind.should eq(kind), label
  case_red_text(revision, subject.span).should eq(source_text), label
  subject.span.start_byte.should be >= node.span.start_byte, label
  subject.span.end_byte.should be <= node.span.end_byte, label
  if expected_name
    subject.name.should eq(expected_name), label
  end
end

describe "ordinary subject-bearing Case grammar" do
  CASE_RED_FIXTURES.each do |fixture_name, fixture_sha, pin_observation, candidate_expectation, expected_case_count|
    it "#{fixture_name}: Pin #{pin_observation}; candidate expects #{candidate_expectation}" do
      source = File.read(File.join(CASE_RED_FIXTURE_ROOT, fixture_name))
      Digest::SHA256.hexdigest(source).should eq(fixture_sha)
      revision, result = case_red_parse(source, fixture_name)
      issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"

      case candidate_expectation
      when "Complete"
        result.status.should eq(AdamasV2::ParseStatus::Complete), issue
        result.issue.should be_nil
        tree = result.tree.not_nil!
        case_nodes = tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::Case }
        case_nodes.size.should eq(expected_case_count)
        case_nodes.each { |node| case_red_assert_shape!(revision, tree, node, fixture_name) }

        case fixture_name
        when "01-nominal-method.cr"
          case_red_assert_subject!(revision, tree, case_nodes.first, AdamasV2::SyntaxNodeKind::Var, "value", "value", fixture_name)
        when "03-free-function.cr"
          method = tree.resolve(tree.root)
          method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef), fixture_name
          method.name.should eq("choose"), fixture_name
          method.span.start_byte.should eq(0_i64), fixture_name
          case_red_text(revision, method.span).should eq(source.chomp("\n")), fixture_name
          method.children.size.should eq(2), fixture_name
          signature = tree.resolve(method.children[0])
          signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature), fixture_name
          signature.children.size.should eq(1), fixture_name
          parameter = tree.resolve(signature.children.first)
          parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter), fixture_name
          parameter.name.should eq("value"), fixture_name
          case_red_text(revision, parameter.name_span.not_nil!).should eq("value"), fixture_name
          body = tree.resolve(method.children[1])
          body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody), fixture_name
          body.children.should eq([case_nodes.first.ref]), fixture_name
          case_red_assert_subject!(revision, tree, case_nodes.first, AdamasV2::SyntaxNodeKind::Var, "value", "value", fixture_name)
        when "04-each-do-body.cr"
          wrapper = tree.resolve(tree.root)
          wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock), fixture_name
          wrapper.children.size.should eq(2), fixture_name
          call = tree.resolve(wrapper.children[0])
          call.kind.should eq(AdamasV2::SyntaxNodeKind::Call), fixture_name
          call.name.should eq("each"), fixture_name
          block = tree.resolve(wrapper.children[1])
          block.kind.should eq(AdamasV2::SyntaxNodeKind::Block), fixture_name
          block.block_parameters.map(&.name).should eq(["item"]), fixture_name
          block.children.should eq([case_nodes.first.ref]), fixture_name
          case_red_assert_subject!(revision, tree, case_nodes.first, AdamasV2::SyntaxNodeKind::Var, "item", "item", fixture_name)
          case_red_text(revision, wrapper.span).should eq(source.chomp("\n")), fixture_name
        when "05-if-body.cr"
          control = tree.resolve(tree.root)
          control.kind.should eq(AdamasV2::SyntaxNodeKind::If), fixture_name
          control.children.size.should eq(3), fixture_name
          control.span.start_byte.should eq(0_i64), fixture_name
          case_red_text(revision, control.span).should eq(source.chomp("\n")), fixture_name
          control_end = control.end_span.not_nil!
          case_red_text(revision, control_end).should eq("end"), fixture_name
          control.span.end_byte.should eq(control_end.end_byte), fixture_name
          condition = tree.resolve(control.children[0])
          condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral), fixture_name
          case_red_text(revision, condition.span).should eq("true"), fixture_name
          tree.resolve(control.children[1]).ref.should eq(case_nodes.first.ref), fixture_name
          case_red_assert_subject!(revision, tree, case_nodes.first, AdamasV2::SyntaxNodeKind::NumberLiteral, "1", nil, fixture_name)
          case_red_text(revision, case_nodes.first.span).should eq("case 1\n  when 1\n    2\n  else\n    3\n  end"), fixture_name
          otherwise = tree.resolve(control.children[2])
          otherwise.kind.should eq(AdamasV2::SyntaxNodeKind::Nop), fixture_name
          otherwise.children.should be_empty, fixture_name
          otherwise.span.start_byte.should eq(control_end.start_byte), fixture_name
          otherwise.span.end_byte.should eq(control_end.start_byte), fixture_name
          parent = tree.nodes.find { |node| node.children.includes?(case_nodes.first.ref) }.not_nil!
          parent.ref.should eq(control.ref), fixture_name
        when "02-file-top-level.cr", "06-local-assignment-rhs.cr", "07-direct-call-argument.cr", "09-inline-when-then.cr"
          case_red_assert_subject!(revision, tree, case_nodes.first, AdamasV2::SyntaxNodeKind::NumberLiteral, "1", nil, fixture_name)
        when "08-nested-case-in-when-body.cr"
          outer_subject_case = case_nodes.max_by { |node| node.span.end_byte - node.span.start_byte }.not_nil!
          inner_subject_case = case_nodes.min_by { |node| node.span.end_byte - node.span.start_byte }.not_nil!
          case_red_assert_subject!(revision, tree, outer_subject_case, AdamasV2::SyntaxNodeKind::NumberLiteral, "1", nil, "#{fixture_name} outer")
          case_red_assert_subject!(revision, tree, inner_subject_case, AdamasV2::SyntaxNodeKind::NumberLiteral, "2", nil, "#{fixture_name} inner")
        end

        case fixture_name
        when "02-file-top-level.cr"
          root = tree.resolve(tree.root)
          (root.kind == AdamasV2::SyntaxNodeKind::Case || root.children.any? { |ref| ref == case_nodes.first.ref }).should be_true
        when "06-local-assignment-rhs.cr"
          assignment = tree.nodes.find do |node|
            node.kind == AdamasV2::SyntaxNodeKind::Assign && node.children.last? == case_nodes.first.ref
          end
          assignment = assignment.not_nil!
          assignment.children.size.should eq(2), fixture_name
          assignment_children = assignment.children.map { |ref| tree.resolve(ref) }
          assignment_children[0].kind.should eq(AdamasV2::SyntaxNodeKind::Var), fixture_name
          assignment_children[0].name.should eq("result"), fixture_name
          case_red_text(revision, assignment_children[0].span).should eq("result"), fixture_name
          assignment_children[1].ref.should eq(case_nodes.first.ref), fixture_name
          case_red_text(revision, assignment.span).should eq(source.chomp("\n")), fixture_name
        when "07-direct-call-argument.cr"
          call = tree.nodes.find do |node|
            node.kind == AdamasV2::SyntaxNodeKind::Call && node.name == "consume" &&
              node.call_form == AdamasV2::CallForm::ParenthesizedDirect && node.children.includes?(case_nodes.first.ref)
          end
          call = call.not_nil!
          call.children.size.should eq(1), fixture_name
          call.children.first.should eq(case_nodes.first.ref), fixture_name
          case_red_text(revision, call.span).should eq(source.chomp("\n")), fixture_name
        when "08-nested-case-in-when-body.cr"
          outer = case_nodes.max_by { |node| node.span.end_byte - node.span.start_byte }.not_nil!
          inner = case_nodes.min_by { |node| node.span.end_byte - node.span.start_byte }.not_nil!
          outer.span.start_byte.should be < inner.span.start_byte
          outer.span.end_byte.should be > inner.span.end_byte
          body = tree.nodes.find do |node|
            node.kind == AdamasV2::SyntaxNodeKind::WhenBody && node.children.includes?(inner.ref)
          end
          body.should_not be_nil
        when "09-inline-when-then.cr"
          arms = tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::WhenArm }
          arms.size.should eq(2)
          arms.each do |arm|
            arm_children = arm.children.map { |ref| tree.resolve(ref) }
            header = arm_children[0]
            body = arm_children[1]
            body.children.size.should eq(1)
            gap = String.new(revision.bytes[header.span.end_byte.to_i...body.span.start_byte.to_i])
            gap.includes?("then").should be_true
          end
        end
      when "Unsupported"
        result.status.should eq(AdamasV2::ParseStatus::Unsupported), issue
        result.issue.should_not be_nil
        result.tree.should be_nil
        result.root.should be_nil
      when "Tree-free refusal"
        result.status.should_not eq(AdamasV2::ParseStatus::Complete), issue
        result.issue.should_not be_nil
        result.tree.should be_nil
        result.root.should be_nil
      else
        raise "unknown Case RED expectation: #{candidate_expectation}"
      end
    end
  end

  it "accepts an unchanged nominal Case tree and rejects a forged end-token span" do
    source = File.read(File.join(CASE_RED_FIXTURE_ROOT, "01-nominal-method.cr"))
    revision, result = case_red_parse(source, "case-end-token-forgery")
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    AdamasV2::SyntaxTree.new(revision, tree.arena_id, tree.root, tree.nodes).node_count.should eq(tree.node_count)

    case_node = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::Case }.not_nil!
    original_end = case_node.end_span.not_nil!
    forged_end = AdamasV2::SourceSpan.new(revision, original_end.start_byte + 1, original_end.end_byte)
    forged_nodes = tree.nodes.map do |node|
      if node.ref == case_node.ref
        AdamasV2::SyntaxNode.new(
          node.ref,
          node.kind,
          node.span,
          node.name,
          node.value,
          node.children,
          call_form: node.call_form,
          name_span: node.name_span,
          path_is_absolute: node.path_is_absolute,
          is_struct: node.is_struct,
          is_abstract: node.is_abstract,
          visibility: node.visibility,
          end_span: forged_end,
          integer_literal: node.integer_literal,
          block_parameters: node.block_parameters,
          header_span: node.header_span
        )
      else
        node
      end
    end
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, tree.arena_id, tree.root, forged_nodes)
    end
  end
end
