require "../spec_helper"

private def case_arm_assignment_rhs_if_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-arm-assignment-rhs-if-#{label}", "mem://case-arm-assignment-rhs-if/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def case_arm_assignment_rhs_if_slice(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def case_arm_assignment_rhs_if_complete(source : String, label : String) : AdamasV2::SyntaxTree
  parsed = case_arm_assignment_rhs_if_parse(source, label)
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  parsed.issue.should be_nil
  parsed.tree.not_nil!
end

private def case_arm_assignment_rhs_if_unsupported(source : String, label : String) : Nil
  parsed = case_arm_assignment_rhs_if_parse(source, label)
  parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), parsed.issue.try(&.message)
  parsed.tree.should be_nil
  parsed.root.should be_nil
  parsed.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
end

private def case_arm_assignment_rhs_if_parent_indices(tree : AdamasV2::SyntaxTree) : Array(Int32)
  nodes = tree.nodes
  parents = Array(Int32).new(nodes.size, -1)
  nodes.each do |parent|
    parent.children.each do |child|
      parents[child.index.to_i32] = parent.ref.index.to_i32
    end
  end
  parents
end

private def case_arm_assignment_rhs_if_copy_name(
  node : AdamasV2::SyntaxNode,
  name : String,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    node.span,
    name,
    node.value,
    node.children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def case_arm_assignment_rhs_if_copy_kind(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    node.span,
    node.name,
    node.value,
    node.children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

module AdamasV2
  # Expose only the narrow result needed to adversarially exercise the private
  # owner fact without widening production visibility.
  def self.case_arm_assignment_rhs_if_owner_method_for_spec!(
    nodes : Array(SyntaxNode),
    assignment_index : Int32,
    parents : Array(Int32),
  ) : Int32?
    fact = AssignmentRhsIfCaseArmOwnerFact.authenticate(nodes, assignment_index, parents)
    fact ? fact.method_index : nil
  end
end

describe "assignment RHS If in a direct-self Case arm" do
  it "admits a complete nested value-If assignment as a direct WhenBody statement" do
    source = <<-CRYSTAL
      class CaseArmAssignmentRhsIfProbe
        def self.value_for(selected : Bool, magnitude : Int32) : Int32
          case selected
          when true
            value = if magnitude == 0
              if magnitude == 1
                10
              else
                11
              end
            else
              12
            end
            value
          else
            magnitude
          end
        end
      end
      CRYSTAL
    parsed = case_arm_assignment_rhs_if_parse(source, "direct-when-body")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.issue.should be_nil
    tree = parsed.tree.not_nil!

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "value_for" }.not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.kind.method_body?.should be_true
    method_body.children.size.should eq(1)
    case_node = tree.resolve(method_body.children.first)
    case_node.kind.case?.should be_true
    case_node.children.size.should eq(3)

    arm = tree.resolve(case_node.children[1])
    arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm)
    arm.children.size.should eq(2)
    header = tree.resolve(arm.children[0])
    body = tree.resolve(arm.children[1])
    header.kind.should eq(AdamasV2::SyntaxNodeKind::WhenHeader)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody)
    body.children.size.should eq(2)

    assignment = tree.resolve(body.children[0])
    readback = tree.resolve(body.children[1])
    assignment.kind.assign?.should be_true
    tree.resolve(assignment.children[0]).name.should eq("value")
    readback.kind.var?.should be_true
    readback.name.should eq("value")

    outer = tree.resolve(assignment.children[1])
    outer.kind.if?.should be_true
    nested = tree.resolve(outer.children[1])
    nested.kind.if?.should be_true
    case_arm_assignment_rhs_if_slice(source, outer.span).should start_with("if magnitude == 0")
    case_arm_assignment_rhs_if_slice(source, outer.span).should end_with("end")
    case_arm_assignment_rhs_if_slice(source, outer.end_span.not_nil!).should eq("end")
    case_arm_assignment_rhs_if_slice(source, nested.end_span.not_nil!).should eq("end")
    outer.end_span.should_not eq(nested.end_span)
    tree.assignment_rhs_if_member?(outer.ref).should be_true
    tree.assignment_rhs_if_member?(nested.ref).should be_true
  end

  it "admits exact nested Case-arm assignments through both WhenBody and ElseArm" do
    source = <<-CRYSTAL
      class CaseArmAssignmentRhsIfNestedProbe
        def self.run(outer : Bool, inner : Bool) : Int32
          prefix = 0
          case outer
          when true
            case inner
            when true
              when_value = if inner
                1
              else
                2
              end
              when_value
            else
              3
            end
          else
            case inner
            when false
              4
            else
              else_value = if outer
                5
              else
                6
              end
              else_value
            end
          end
          prefix
        end
      end
      CRYSTAL
    tree = case_arm_assignment_rhs_if_complete(source, "nested-when-and-else")
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.kind.method_body?.should be_true
    method_body.children.size.should eq(1)
    method_statements = tree.resolve(method_body.children.first)
    method_statements.kind.expressions?.should be_true

    assignments = tree.nodes.select do |node|
      next false unless node.kind.assign? && node.children.size == 2
      target = tree.resolve(node.children[0])
      target.kind.var? && target.name.in?("when_value", "else_value")
    end
    assignments.size.should eq(2)
    assignments.each do |assignment|
      target = tree.resolve(assignment.children[0])
      value = tree.resolve(assignment.children[1])
      target.name.not_nil!.in?("when_value", "else_value").should be_true
      value.kind.if?.should be_true
      case_arm_assignment_rhs_if_slice(source, value.span).should start_with("if ")
      case_arm_assignment_rhs_if_slice(source, value.end_span.not_nil!).should eq("end")
      tree.assignment_rhs_if_member?(value.ref).should be_true
    end

    outer_case = method_statements.children.map { |ref| tree.resolve(ref) }.find(&.kind.case?).not_nil!
    outer_when_body = tree.resolve(tree.resolve(outer_case.children[1]).children[1])
    nested_when_case = outer_when_body.children.map { |ref| tree.resolve(ref) }.find(&.kind.case?).not_nil!
    nested_when_case.kind.case?.should be_true
    outer_else_arm = tree.resolve(outer_case.children.last)
    outer_else_arm.kind.else_arm?.should be_true
    nested_else_case = outer_else_arm.children.map { |ref| tree.resolve(ref) }.find(&.kind.case?).not_nil!
    nested_else_case.kind.case?.should be_true
  end

  it "requires the exact Case-arm owner chain and refuses forged or non-Case hops" do
    direct_source = <<-CRYSTAL
      class CaseArmAssignmentRhsIfOwnerProbe
        def self.run(flag : Bool) : Int32
          value = if flag
            1
          else
            2
          end
          case flag
          when true
            arm_value = 3
          else
            4
          end
        end
      end
      CRYSTAL
    direct_tree = case_arm_assignment_rhs_if_complete(direct_source, "owner-direct")
    direct_nodes = direct_tree.nodes
    direct_assignment = direct_nodes.find do |node|
      next false unless node.kind.assign? && node.children.size == 2
      direct_tree.resolve(node.children[0]).name == "arm_value"
    end.not_nil!
    direct_parents = case_arm_assignment_rhs_if_parent_indices(direct_tree)
    direct_method = direct_nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    AdamasV2.case_arm_assignment_rhs_if_owner_method_for_spec!(
      direct_nodes,
      direct_assignment.ref.index.to_i32,
      direct_parents
    ).should eq(direct_method.ref.index.to_i32)

    case_node = direct_nodes.find(&.kind.case?).not_nil!
    if_node = direct_nodes.find(&.kind.if?).not_nil!
    forged_parents = direct_parents.dup
    forged_parents[case_node.ref.index.to_i32] = if_node.ref.index.to_i32
    AdamasV2.case_arm_assignment_rhs_if_owner_method_for_spec!(
      direct_nodes,
      direct_assignment.ref.index.to_i32,
      forged_parents
    ).should be_nil

    method_body = direct_tree.resolve(direct_method.children.last)
    method_body.children.size.should eq(1)
    expression_wrapper = direct_tree.resolve(method_body.children.first)
    expression_wrapper.kind.expressions?.should be_true

    # Helper-topology only: preserve the parsed Case edge and parent map while
    # changing its enclosing wrapper kind. This is not a source-authentic
    # candidate or a claim that the parser admits a Case under If.
    forged_wrapper_nodes = direct_nodes.dup
    forged_wrapper_node = case_arm_assignment_rhs_if_copy_kind(
      expression_wrapper,
      AdamasV2::SyntaxNodeKind::If
    )
    forged_wrapper_nodes[expression_wrapper.ref.index.to_i32] = forged_wrapper_node
    AdamasV2.case_arm_assignment_rhs_if_owner_method_for_spec!(
      forged_wrapper_nodes,
      direct_assignment.ref.index.to_i32,
      direct_parents
    ).should be_nil
  end

  it "keeps Case-arm assignment membership tied to its authored target" do
    source = <<-CRYSTAL
      class CaseArmAssignmentRhsIfSourceProbe
        def self.run(flag : Bool) : Int32
          case flag
          when true
            value = if flag
              1
            else
              2
            end
          else
            0
          end
        end
      end
      CRYSTAL
    tree = case_arm_assignment_rhs_if_complete(source, "source-target")
    nodes = tree.nodes
    assignment = nodes.find do |node|
      next false unless node.kind.assign? && node.children.size == 2
      tree.resolve(node.children[1]).kind.if?
    end.not_nil!
    target = tree.resolve(assignment.children[0])
    nodes[target.ref.index.to_i32] = case_arm_assignment_rhs_if_copy_name(target, "forged_target")

    error = expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, nodes)
    end
    error.message.should eq("assignment RHS If tree must match one complete source-authenticated assignment occurrence")
  end

  it "refuses Case-arm RHS If grants below generic control and callback owners" do
    sources = {
      "if-owner" => <<-CRYSTAL,
        class CaseArmAssignmentRhsIfIfOwnerProbe
          def self.run(flag : Bool) : Int32
            if flag
              case flag
              when true
                value = if flag
                  1
                else
                  2
                end
              else
                0
              end
            end
            0
          end
        end
        CRYSTAL
      "while-owner" => <<-CRYSTAL,
        class CaseArmAssignmentRhsIfWhileOwnerProbe
          def self.run(flag : Bool) : Int32
            while flag
              case flag
              when true
                value = if flag
                  1
                else
                  2
                end
              else
                0
              end
              break
            end
            0
          end
        end
        CRYSTAL
      "callback-owner" => <<-CRYSTAL,
        class CaseArmAssignmentRhsIfCallbackOwnerProbe
          def self.run(flag : Bool) : Int32
            invoke do
              case flag
              when true
                value = if flag
                  1
                else
                  2
                end
              else
                0
              end
            end
            0
          end
        end
        CRYSTAL
    }

    sources.each do |label, source|
      case_arm_assignment_rhs_if_unsupported(source, label)
    end
  end
end
