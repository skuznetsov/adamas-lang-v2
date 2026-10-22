require "../spec_helper"

private def assignment_rhs_if_parse(source : String, label : String, budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("assignment-rhs-if-#{label}", "mem://assignment-rhs-if/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, budget).parse
end

private def assignment_rhs_if_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def assignment_rhs_if_assignment(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    next false unless node.kind.assign? && node.children.size == 2

    tree.resolve(node.children[1]).kind.if?
  end.not_nil!
end

private def assignment_rhs_if_assert_shape!(
  result : AdamasV2::ParseResult,
  assignment : AdamasV2::SyntaxNode,
  target_name : String,
  expected_proc_member : Bool = true,
) : AdamasV2::SyntaxNode
  tree = result.tree.not_nil!
  assignment.kind.assign?.should be_true
  assignment.children.size.should eq(2)

  target = tree.resolve(assignment.children[0])
  value = tree.resolve(assignment.children[1])
  target.kind.var?.should be_true
  target.name.should eq(target_name)
  value.kind.if?.should be_true
  value.children.size.should eq(3)
  assignment.span.start_byte.should eq(target.span.start_byte)
  assignment.span.end_byte.should eq(value.span.end_byte)
  assignment_rhs_if_text(result.revision, target.span).should eq(target_name)
  assignment_rhs_if_text(result.revision, value.span).should start_with("if ")
  assignment_rhs_if_text(result.revision, value.span).should end_with("end")
  assignment_rhs_if_text(result.revision, assignment.span).should start_with("#{target_name} = if ")
  assignment_rhs_if_text(result.revision, assignment.span).should end_with("end")
  tree.assignment_rhs_if_member?(value.ref).should eq(expected_proc_member)
  value
end

private def assignment_rhs_if_assert_local_assignment!(
  result : AdamasV2::ParseResult,
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  target_name : String,
  value_text : String,
) : AdamasV2::SyntaxNode
  assignment = tree.resolve(ref)
  assignment.kind.assign?.should be_true
  assignment.children.size.should eq(2)
  target = tree.resolve(assignment.children[0])
  target.kind.var?.should be_true
  target.name.should eq(target_name)
  value = tree.resolve(assignment.children[1])
  assignment_rhs_if_text(result.revision, target.span).should eq(target_name)
  assignment_rhs_if_text(result.revision, value.span).should eq(value_text)
  assignment_rhs_if_text(result.revision, assignment.span).should eq("#{target_name} = #{value_text}")
  assignment
end

private def assignment_rhs_if_has_ancestor_kind?(
  tree : AdamasV2::SyntaxTree,
  ref : AdamasV2::NodeRef,
  expected_kind : AdamasV2::SyntaxNodeKind,
) : Bool
  current = ref
  while current != tree.root
    parent = tree.nodes.find { |node| node.children.includes?(current) }
    return false unless parent
    return true if parent.kind == expected_kind

    current = parent.ref
  end
  false
end

private def assignment_rhs_if_assert_postfix_assignment!(
  result : AdamasV2::ParseResult,
  control_kind : AdamasV2::SyntaxNodeKind,
  source_text : String,
) : Nil
  tree = result.tree.not_nil!
  control = tree.nodes.find(&.kind.==(control_kind)).not_nil!
  control.children.size.should eq(3)
  control.end_span.should be_nil
  assignment_rhs_if_text(result.revision, control.span).should eq(source_text)
  tree.assignment_rhs_if_member?(control.ref).should be_false

  condition = tree.resolve(control.children[0])
  condition.kind.var?.should be_true
  condition.name.should eq("flag")

  assignment = tree.resolve(control.children[1])
  assignment.kind.assign?.should be_true
  assignment.children.size.should eq(2)
  target = tree.resolve(assignment.children[0])
  target.kind.var?.should be_true
  target.name.should eq("value")
  value = tree.resolve(assignment.children[1])
  value.kind.var?.should be_true
  value.name.should eq("flag")
  tree.resolve(control.children[2]).kind.nop?.should be_true
end

private def assignment_rhs_if_depth(tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef) : Int32
  node = tree.resolve(ref)
  children = node.children
  return 1 if children.empty?

  children.map { |child| assignment_rhs_if_depth(tree, child) }.max + 1
end

private def assignment_rhs_if_fail(source : String, label : String) : AdamasV2::ParseResult
  result = assignment_rhs_if_parse(source, label)
  result.status.should_not eq(AdamasV2::ParseStatus::Complete)
  result.tree.should be_nil
  result.root.should be_nil
  result
end

describe "assignment RHS prefix If values" do
  it "parses the retained nested ClassDef fixture with complete If values in a direct Expressions member" do
    path = File.join(__DIR__, "fixtures", "parser_source_span_assignment_rhs_if", "nested_class.cr")
    source = File.read(path)
    result = assignment_rhs_if_parse(source, "nested-class")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    assignment = assignment_rhs_if_assignment(tree)
    target = tree.resolve(assignment.children[0])
    value = tree.resolve(assignment.children[1])
    target.kind.var?.should be_true
    target.name.should eq("value")
    value.kind.if?.should be_true
    assignment_rhs_if_text(result.revision, value.end_span.not_nil!).should eq("end")
    assignment_rhs_if_text(result.revision, value.span).should start_with("if flag")
    assignment_rhs_if_text(result.revision, value.span).should end_with("end")

    outer_then = tree.resolve(value.children[1])
    outer_else = tree.resolve(value.children[2])
    outer_then.kind.if?.should be_true
    outer_else.kind.number_literal?.should be_true
    nested = outer_then
    assignment_rhs_if_text(result.revision, nested.end_span.not_nil!).should eq("end")
    nested.end_span.should_not eq(value.end_span)

    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "value_for" }.not_nil!
    body = tree.resolve(method.children.last)
    body.kind.method_body?.should be_true
    body.children.size.should eq(1)
    statements = tree.resolve(body.children.first)
    statements.kind.expressions?.should be_true
    statements.children.first.should eq(assignment.ref)
  end

  it "accepts a singleton-body assignment in a direct-self ModuleDef method" do
    path = File.join(__DIR__, "fixtures", "parser_source_span_assignment_rhs_if", "module_single.cr")
    source = File.read(path)
    result = assignment_rhs_if_parse(source, "module-single")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    module_node = tree.nodes.find(&.kind.module_def?).not_nil!
    body = tree.resolve(module_node.children.last)
    method = tree.resolve(body.children.first)
    method.kind.method_def?.should be_true
    method.name.should eq("value_for")
    method_body = tree.resolve(method.children.last)
    method_body.children.size.should eq(1)
    assignment = tree.resolve(method_body.children.first)
    assignment.kind.assign?.should be_true
    tree.resolve(assignment.children.last).kind.if?.should be_true
  end

  it "wraps completed local assignments in shared postfix If and Unless control nodes" do
    source = <<-CRYSTAL
      class AssignmentIfPostfixCompatibilityProbe
        def self.run(flag : Bool) : Bool
          value = flag if flag
          value = flag unless flag
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(source, "postfix-rhs-compatibility")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    tree.nodes.count { |node| node.kind.if? || node.kind.unless? }.should eq(2)
    assignment_rhs_if_assert_postfix_assignment!(
      result,
      AdamasV2::SyntaxNodeKind::If,
      "value = flag if flag"
    )
    assignment_rhs_if_assert_postfix_assignment!(
      result,
      AdamasV2::SyntaxNodeKind::Unless,
      "value = flag unless flag"
    )
  end

  it "keeps following statement If chains and sibling method chains correctly separated" do
    source = <<-CRYSTAL
      class MixedAssignmentIfProbe
        def self.first(flag : Bool, nested : Bool) : Int32
          value = if flag
            if nested
              1
            else
              2
            end
          else
            3
          end
          if flag
            value
          elsif nested
            4
          else
            5
          end
          value
        end

        def self.second(flag : Bool) : Int32
          if flag
            6
          elsif !flag
            7
          else
            8
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(source, "mixed-statement-chain")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    value_if = tree.resolve(assignment_rhs_if_assignment(tree).children.last)
    value_if.kind.if?.should be_true
    linked = tree.nodes.select { |node| node.kind.if? && tree.if_chain_member?(node.ref) }
    linked.size.should eq(4)
  end

  it "handles three whole-arm value-If levels with a non-ASCII local target" do
    source = <<-CRYSTAL
      class DeepAssignmentIfProbe
        def self.run(outer : Bool, middle : Bool, inner : Bool) : Int32
          éclair = if outer
            if middle
              1
            else
              if inner
                2
              else
                3
              end
            end
          else
            4
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(source, "unicode-three-level-nesting")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    assignment = assignment_rhs_if_assignment(tree)
    tree.resolve(assignment.children[0]).name.should eq("éclair")
    outer = tree.resolve(assignment.children[1])
    middle = tree.resolve(outer.children[1])
    inner = tree.resolve(middle.children[2])
    outer.kind.if?.should be_true
    middle.kind.if?.should be_true
    inner.kind.if?.should be_true
    tree.resolve(inner.children[1]).integer_literal.not_nil!.value.should eq(2_i64)
    tree.resolve(inner.children[2]).integer_literal.not_nil!.value.should eq(3_i64)
    tree.resolve(outer.children[2]).integer_literal.not_nil!.value.should eq(4_i64)
    tree.nodes.count(&.kind.if?).should eq(3)
  end

  it "accepts semicolon, comment, and CRLF arm separators" do
    source = <<-CRYSTAL
      class AssignmentIfSeparatorProbe
        def self.run(flag : Bool) : Int32
          value = if flag; # condition separator
            1; # then separator
          else; # else separator
            2; # else-value separator
          end
        end
      end
      CRYSTAL

    {"lf" => source, "crlf" => source.gsub("\n", "\r\n")}.each do |label, candidate|
      result = assignment_rhs_if_parse(candidate, "separators-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

      tree = result.tree.not_nil!
      assignment = assignment_rhs_if_assignment(tree)
      value = tree.resolve(assignment.children[1])
      value.kind.if?.should be_true
      tree.resolve(value.children[1]).integer_literal.not_nil!.value.should eq(1_i64)
      tree.resolve(value.children[2]).integer_literal.not_nil!.value.should eq(2_i64)
    end
  end

  it "preserves parenthesized condition and ordinary arm expressions" do
    source = <<-CRYSTAL
      class AssignmentIfParenthesizedProbe
        def self.run(flag : Bool) : Int32
          value = if (flag)
            (1)
          else
            (2)
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(source, "parenthesized-expressions")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    value = tree.resolve(assignment_rhs_if_assignment(tree).children[1])
    condition = tree.resolve(value.children[0])
    then_value = tree.resolve(value.children[1])
    else_value = tree.resolve(value.children[2])
    condition.kind.expressions_paren?.should be_true
    then_value.kind.expressions_paren?.should be_true
    else_value.kind.expressions_paren?.should be_true
    tree.resolve(condition.children.first).kind.var?.should be_true
    tree.resolve(then_value.children.first).integer_literal.not_nil!.value.should eq(1_i64)
    tree.resolve(else_value.children.first).integer_literal.not_nil!.value.should eq(2_i64)
    assignment_rhs_if_text(result.revision, then_value.span).should eq("(1)")
    assignment_rhs_if_text(result.revision, else_value.span).should eq("(2)")
  end

  it "keeps a new assignment target initializing through the condition and every nested arm" do
    cases = {
      "condition" => <<-CRYSTAL,
        class InitializingConditionProbe
          def self.value_for(flag : Bool) : Int32
            value = if value
              1
            else
              2
            end
          end
        end
        CRYSTAL
      "outer-then" => <<-CRYSTAL,
        class InitializingOuterThenProbe
          def self.value_for(flag : Bool) : Int32
            value = if flag
              value
            else
              2
            end
          end
        end
        CRYSTAL
      "outer-else" => <<-CRYSTAL,
        class InitializingOuterElseProbe
          def self.value_for(flag : Bool) : Int32
            value = if flag
              1
            else
              value
            end
          end
        end
        CRYSTAL
      "nested-then" => <<-CRYSTAL,
        class InitializingNestedThenProbe
          def self.value_for(flag : Bool, nested : Bool) : Int32
            value = if flag
              if nested
                value
              else
                2
              end
            else
              3
            end
          end
        end
        CRYSTAL
      "nested-else" => <<-CRYSTAL,
        class InitializingNestedElseProbe
          def self.value_for(flag : Bool, nested : Bool) : Int32
            value = if flag
              if nested
                1
              else
                value
              end
            else
              3
            end
          end
        end
        CRYSTAL
    }

    cases.each do |label, source|
      result = assignment_rhs_if_fail(source, "self-initialization-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), label
      result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization), label
      rhs_start = source.index("value = if").not_nil! + "value = if".bytesize
      offending_read = source.index("value", rhs_start).not_nil!
      result.issue.not_nil!.range.start_byte.should eq(offending_read.to_i64), label
    end
  end

  it "mints independent statement grants and permits reading an already-bound assignment target" do
    source = <<-CRYSTAL
      class BoundAssignmentIfProbe
        def self.values(flag : Bool, other : Bool) : Int32
          value = 0
          first = if flag
            value
          else
            1
          end
          second = if other
            first
          else
            2
          end
          value = if flag
            value
          else
            second
          end
          value
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(source, "bound-reuse-and-independent-grants")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    assignments = tree.nodes.select do |node|
      node.kind.assign? && node.children.size == 2 && tree.resolve(node.children[1]).kind.if?
    end
    assignments.size.should eq(3)
    assignments.map { |node| tree.resolve(node.children[0]).name }.should eq(["first", "second", "value"])
  end

  it "admits assignment RHS If in both direct-self and receiver-free methods" do
    source = <<-CRYSTAL
      class AssignmentIfScopeEscapeProbe
        def self.eligible(flag : Bool) : Int32
          value = if flag
            1
          else
            2
          end
        end

        def receiver_free(flag : Bool) : Int32
          value = if flag
            3
          else
            4
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(source, "scope-escape")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    {"eligible", "receiver_free"}.each do |method_name|
      method = tree.nodes.find do |node|
        node.kind.method_def? && node.name == method_name
      end.not_nil!
      body = tree.resolve(method.children.last)
      body.kind.method_body?.should be_true
      assignments = tree.nodes.select do |node|
        node.kind.assign? && node.children.size == 2 &&
          tree.resolve(node.children[1]).kind.if? &&
          node.span.start_byte >= body.span.start_byte && node.span.end_byte <= body.span.end_byte
      end
      assignments.size.should eq(1), method_name
      assignment_rhs_if_assert_shape!(result, assignments.first, "value")
    end
  end

  it "admits assignment RHS If in existing control, callback, visibility, and signature owners" do
    sources = {
      "control-body" => <<-CRYSTAL,
        class AssignmentIfControlBodyProbe
          def self.run(flag : Bool) : Int32
            if flag
              value = if flag
                1
              else
                2
              end
            else
              3
            end
          end
        end
        CRYSTAL
      "callback-body" => <<-CRYSTAL,
        class AssignmentIfCallbackBodyProbe
          def self.run(items : Array(Int32), flag : Bool) : Int32
            items.each do |item|
              value = if flag
                item
              else
                0
              end
            end
            0
          end
        end
        CRYSTAL
      "visibility-self-method" => <<-CRYSTAL,
        class AssignmentIfVisibilityProbe
          private def self.run(flag : Bool) : Int32
            value = if flag
              1
            else
              2
            end
          end
        end
        CRYSTAL
      "generic-nilable-direct-self-signature" => <<-CRYSTAL,
        class AssignmentIfGenericNilableProbe
          def self.run(values : Array(Int32)?) : Int32
            value = if values
              1
            else
              2
            end
          end
        end
        CRYSTAL
    }

    sources.each do |label, source|
      result = assignment_rhs_if_parse(source, "previous-owner-negative-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      assignment = assignment_rhs_if_assignment(tree)
      value = assignment_rhs_if_assert_shape!(result, assignment, "value")

      if label == "control-body"
        parent = tree.nodes.find { |node| node.children.includes?(assignment.ref) }.not_nil!
        parent.kind.if?.should be_true
        parent.children[1].should eq(assignment.ref)
      elsif label == "callback-body"
        assignment_rhs_if_has_ancestor_kind?(tree, assignment.ref, AdamasV2::SyntaxNodeKind::Block).should be_true
      elsif label == "visibility-self-method"
        method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
        method.visibility.should be_nil
        wrapper = tree.nodes.find do |node|
          node.kind.visibility_modifier? && node.children == [method.ref]
        end.not_nil!
        wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
        wrapper.children.should eq([method.ref])
        assignment_rhs_if_text(result.revision, wrapper.span).should start_with("private def self.run")
        tree.nodes.any? { |node| node.kind.nominal_body? && node.children.includes?(wrapper.ref) }.should be_true
      else
        tree.nodes.any?(&.kind.nilable_type?).should be_true
      end

      tree.resolve(assignment.children[1]).ref.should eq(value.ref)
    end
  end

  it "admits a method statement If whose condition assigns a nested If value" do
    source = <<-CRYSTAL
      class AssignmentIfConditionSlotProbe
        def self.value_for(flag : Bool) : Int32
          if selected = if flag
              1
            else
              2
            end
            selected
          else
            3
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(source, "method-if-condition")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    nested_assignment = assignment_rhs_if_assignment(tree)
    nested_value = assignment_rhs_if_assert_shape!(
      result, nested_assignment, "selected", expected_proc_member: false
    )
    outer = tree.nodes.find do |node|
      node.kind.if? && assignment_rhs_if_text(result.revision, node.span).starts_with?("if selected =")
    end.not_nil!
    outer.children.size.should eq(3)
    outer.children[0].should eq(nested_assignment.ref)
    outer_condition = tree.resolve(outer.children[0])
    outer_condition.kind.assign?.should be_true
    condition_target = tree.resolve(outer_condition.children[0])
    condition_target.kind.var?.should be_true
    condition_target.name.should eq("selected")
    assignment_rhs_if_text(result.revision, condition_target.span).should eq("selected")
    outer_condition.children[1].should eq(nested_value.ref)

    nested_value.children.size.should eq(3)
    nested_condition = tree.resolve(nested_value.children[0])
    nested_condition.kind.var?.should be_true
    nested_condition.name.should eq("flag")
    tree.resolve(nested_value.children[1]).integer_literal.not_nil!.value.should eq(1_i64)
    tree.resolve(nested_value.children[2]).integer_literal.not_nil!.value.should eq(2_i64)
    assignment_rhs_if_text(result.revision, nested_value.span).should start_with("if flag")
    assignment_rhs_if_text(result.revision, nested_value.end_span.not_nil!).should eq("end")

    outer_then = tree.resolve(outer.children[1])
    outer_then.kind.var?.should be_true
    outer_then.name.should eq("selected")
    outer_else = tree.resolve(outer.children[2])
    outer_else.integer_literal.not_nil!.value.should eq(3_i64)
    assignment_rhs_if_text(result.revision, outer.span).should start_with("if selected = if flag")
    assignment_rhs_if_text(result.revision, outer.end_span.not_nil!).should eq("end")
    tree.assignment_rhs_if_member?(outer.ref).should be_false
  end

  it "admits an assignment-valued If condition" do
    source = <<-CRYSTAL
      class AssignmentIfConditionAssignmentProbe
        def self.run(flag : Bool, other : Bool) : Int32
          value = if selected = flag
            1
          else
            2
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(source, "condition-assignment")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = assignment_rhs_if_assignment(tree)
    control = assignment_rhs_if_assert_shape!(result, assignment, "value", expected_proc_member: false)

    condition_assignment = tree.resolve(control.children[0])
    condition_assignment.kind.assign?.should be_true
    condition_assignment.children.size.should eq(2)
    target = tree.resolve(condition_assignment.children[0])
    target.kind.var?.should be_true
    target.name.should eq("selected")
    assignment_rhs_if_text(result.revision, target.span).should eq("selected")
    assigned_value = tree.resolve(condition_assignment.children[1])
    assigned_value.kind.var?.should be_true
    assigned_value.name.should eq("flag")
    assignment_rhs_if_text(result.revision, assigned_value.span).should eq("flag")
    tree.resolve(control.children[1]).integer_literal.not_nil!.value.should eq(1_i64)
    tree.resolve(control.children[2]).integer_literal.not_nil!.value.should eq(2_i64)
  end

  it "admits an implicit else in an assignment-RHS If" do
    source = <<-CRYSTAL
      class AssignmentIfMissingElseProbe
        def self.run(flag : Bool) : Int32
          value = if flag
            1
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(source, "missing-else")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = assignment_rhs_if_assignment(tree)
    control = assignment_rhs_if_assert_shape!(result, assignment, "value", expected_proc_member: false)
    tree.resolve(control.children[0]).name.should eq("flag")
    tree.resolve(control.children[1]).integer_literal.not_nil!.value.should eq(1_i64)
    implicit_else = tree.resolve(control.children[2])
    implicit_else.kind.nop?.should be_true
    assignment_rhs_if_text(result.revision, control.end_span.not_nil!).should eq("end")
  end

  it "admits an If-plus-operator expression as a complete outer value arm" do
    source = <<-CRYSTAL
      class AssignmentIfNestedArmProbe
        def self.run(flag : Bool, nested : Bool) : Int32
          value = if flag
            if nested
              1
            else
              2
            end + 3
          else
            4
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(source, "nested-if-arm-plus-three")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    assignment = assignment_rhs_if_assignment(tree)
    outer = assignment_rhs_if_assert_shape!(
      result, assignment, "value", expected_proc_member: false
    )
    outer_then = tree.resolve(outer.children[1])
    outer_then.kind.call?.should be_true
    outer_then.call_form.should eq(AdamasV2::CallForm::Operator)
    outer_then.name.should eq("+")
    outer_then.children.size.should eq(2)

    nested = tree.resolve(outer_then.children[0])
    nested.kind.if?.should be_true
    nested.children.size.should eq(3)
    nested_condition = tree.resolve(nested.children[0])
    nested_condition.kind.var?.should be_true
    nested_condition.name.should eq("nested")
    tree.resolve(nested.children[1]).integer_literal.not_nil!.value.should eq(1_i64)
    tree.resolve(nested.children[2]).integer_literal.not_nil!.value.should eq(2_i64)
    assignment_rhs_if_text(result.revision, nested.span).should start_with("if nested")
    assignment_rhs_if_text(result.revision, nested.span).should end_with("end")
    tree.assignment_rhs_if_member?(nested.ref).should be_false

    plus_three = tree.resolve(outer_then.children[1])
    plus_three.integer_literal.not_nil!.value.should eq(3_i64)
    assignment_rhs_if_text(result.revision, plus_three.span).should eq("3")
    assignment_rhs_if_text(result.revision, outer_then.span).should start_with("if nested")
    assignment_rhs_if_text(result.revision, outer_then.span).should end_with("end + 3")
    tree.resolve(outer.children[2]).integer_literal.not_nil!.value.should eq(4_i64)
    assignment_rhs_if_text(result.revision, outer.end_span.not_nil!).should eq("end")
  end

  it "admits direct local assignments in value-If arms" do
    sources = {
      "then-assignment" => <<-CRYSTAL,
        class AssignmentIfThenAssignmentProbe
          def self.run(flag : Bool) : Int32
            value = if flag
              selected = 1
            else
              2
            end
          end
        end
        CRYSTAL
      "else-assignment" => <<-CRYSTAL,
        class AssignmentIfElseAssignmentProbe
          def self.run(flag : Bool) : Int32
            value = if flag
              1
            else
              selected = 2
            end
          end
        end
        CRYSTAL
    }

    sources.each do |label, source|
      result = assignment_rhs_if_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      assignment = assignment_rhs_if_assignment(tree)
      control = assignment_rhs_if_assert_shape!(result, assignment, "value", expected_proc_member: false)
      slot = label == "then-assignment" ? 1 : 2
      branch = tree.resolve(control.children[slot])
      branch.kind.assign?.should be_true
      branch.children.size.should eq(2)
      target = tree.resolve(branch.children[0])
      target.kind.var?.should be_true
      target.name.should eq("selected")
      assignment_rhs_if_text(result.revision, target.span).should eq("selected")
      value = tree.resolve(branch.children[1])
      value.kind.number_literal?.should be_true
      assignment_rhs_if_text(result.revision, value.span).should eq(slot == 1 ? "1" : "2")
      assignment_rhs_if_text(result.revision, branch.span).should eq(slot == 1 ? "selected = 1" : "selected = 2")
    end
  end

  it "admits nested local and index assignments in If conditions and arms" do
    condition_call = <<-CRYSTAL
      class AssignmentIfConditionCallAssignmentProbe
        def self.run(flag : Bool) : Int32
          value = if predicate(selected = flag)
            1
          else
            2
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(condition_call, "condition-call-assignment")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = assignment_rhs_if_assert_shape!(
      result, assignment_rhs_if_assignment(tree), "value", expected_proc_member: false
    )
    predicate = tree.resolve(control.children[0])
    predicate.kind.call?.should be_true
    predicate.name.should eq("predicate")
    predicate.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    predicate.children.size.should eq(1)
    assignment_rhs_if_assert_local_assignment!(
      result, tree, predicate.children[0], "selected", "flag"
    )
    assignment_rhs_if_text(result.revision, predicate.span).should eq("predicate(selected = flag)")

    condition_index = <<-CRYSTAL
      class AssignmentIfConditionIndexAssignmentProbe
        def self.run(values : Array(Int32)) : Int32
          value = if values[selected = 0]
            1
          else
            2
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(condition_index, "condition-index-assignment")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = assignment_rhs_if_assert_shape!(
      result, assignment_rhs_if_assignment(tree), "value", expected_proc_member: false
    )
    read = tree.resolve(control.children[0])
    read.kind.call?.should be_true
    read.call_form.should eq(AdamasV2::CallForm::IndexRead)
    read.name.should eq("[]")
    read.children.size.should eq(2)
    tree.resolve(read.children[0]).name.should eq("values")
    assignment_rhs_if_assert_local_assignment!(
      result, tree, read.children[1], "selected", "0"
    )
    assignment_rhs_if_text(result.revision, read.span).should eq("values[selected = 0]")

    condition_index_write = <<-CRYSTAL
      class AssignmentIfConditionIndexWriteProbe
        def self.run(values : Array(Int32), flag : Bool) : Int32
          value = if values[0] = flag
            1
          else
            2
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(condition_index_write, "condition-index-write")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = assignment_rhs_if_assert_shape!(
      result, assignment_rhs_if_assignment(tree), "value", expected_proc_member: false
    )
    write = tree.resolve(control.children[0])
    write.kind.call?.should be_true
    write.call_form.should eq(AdamasV2::CallForm::IndexWrite)
    write.name.should eq("[]=")
    write.children.size.should eq(3)
    tree.resolve(write.children[0]).name.should eq("values")
    assignment_rhs_if_text(result.revision, tree.resolve(write.children[1]).span).should eq("0")
    tree.resolve(write.children[2]).name.should eq("flag")
    assignment_rhs_if_text(result.revision, write.span).should eq("values[0] = flag")

    then_call = <<-CRYSTAL
      class AssignmentIfThenCallAssignmentProbe
        def self.run(flag : Bool) : Int32
          value = if flag
            consume(selected = 1)
          else
            2
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(then_call, "then-call-assignment")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = assignment_rhs_if_assert_shape!(
      result, assignment_rhs_if_assignment(tree), "value", expected_proc_member: false
    )
    then_value = tree.resolve(control.children[1])
    then_value.kind.call?.should be_true
    then_value.name.should eq("consume")
    then_value.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    then_value.children.size.should eq(1)
    assignment_rhs_if_assert_local_assignment!(
      result, tree, then_value.children[0], "selected", "1"
    )
    assignment_rhs_if_text(result.revision, then_value.span).should eq("consume(selected = 1)")

    else_index = <<-CRYSTAL
      class AssignmentIfElseIndexAssignmentProbe
        def self.run(flag : Bool, values : Array(Int32)) : Int32
          value = if flag
            1
          else
            values[selected = 2]
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(else_index, "else-index-assignment")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = assignment_rhs_if_assert_shape!(
      result, assignment_rhs_if_assignment(tree), "value", expected_proc_member: false
    )
    read = tree.resolve(control.children[2])
    read.kind.call?.should be_true
    read.call_form.should eq(AdamasV2::CallForm::IndexRead)
    read.name.should eq("[]")
    read.children.size.should eq(2)
    tree.resolve(read.children[0]).name.should eq("values")
    assignment_rhs_if_assert_local_assignment!(
      result, tree, read.children[1], "selected", "2"
    )
    assignment_rhs_if_text(result.revision, read.span).should eq("values[selected = 2]")

    then_index_write = <<-CRYSTAL
      class AssignmentIfThenIndexWriteProbe
        def self.run(flag : Bool, values : Array(Int32)) : Int32
          value = if flag
            values[0] = 1
          else
            2
          end
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(then_index_write, "then-index-write")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    control = assignment_rhs_if_assert_shape!(
      result, assignment_rhs_if_assignment(tree), "value", expected_proc_member: false
    )
    write = tree.resolve(control.children[1])
    write.kind.call?.should be_true
    write.call_form.should eq(AdamasV2::CallForm::IndexWrite)
    write.name.should eq("[]=")
    write.children.size.should eq(3)
    tree.resolve(write.children[0]).name.should eq("values")
    assignment_rhs_if_text(result.revision, tree.resolve(write.children[1]).span).should eq("0")
    assignment_rhs_if_text(result.revision, tree.resolve(write.children[2]).span).should eq("1")
    assignment_rhs_if_text(result.revision, write.span).should eq("values[0] = 1")
  end

  it "preserves historical root assignment-RHS If syntax without feature membership" do
    sources = {
      "single-expression-arms"          => "value = if true\n  1\nelse\n  2\nend\n",
      "multi-statement-assignment-arms" => <<-CRYSTAL,
        value = if true
          first = 1
          first
        else
          second = 2
          second
        end
        CRYSTAL
      "complete-rhs-followed-by-addition" => "value = if true; 1; else; 2; end + 1\n",
    }

    sources.each do |label, source|
      result = assignment_rhs_if_parse(source, "legacy-root-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      result.tree.should_not be_nil
      result.root.should_not be_nil
      tree = result.tree.not_nil!
      if_start = source.index("if true").not_nil!.to_i64
      value_ifs = tree.nodes.select do |node|
        node.kind.if? && node.span.start_byte == if_start
      end
      value_ifs.should_not be_empty
      value_ifs.each { |value_if| tree.assignment_rhs_if_member?(value_if.ref).should be_false }
    end
  end

  it "parses a top-level postfix control after a value If around the assignment" do
    source = "value = if true; 1; else; 2; end if true\n"
    result = assignment_rhs_if_parse(source, "root-postfix-after-value-if")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    outer = tree.nodes.find do |node|
      node.kind.if? && node.span.start_byte == 0 &&
        assignment_rhs_if_text(result.revision, node.span) == source.rstrip('\n')
    end.not_nil!
    outer.children.size.should eq(3)
    outer_condition = tree.resolve(outer.children[0])
    outer_condition.kind.bool_literal?.should be_true
    outer_condition.value.should eq("true")

    assignment = tree.resolve(outer.children[1])
    assignment.kind.assign?.should be_true
    assignment.children.size.should eq(2)
    target = tree.resolve(assignment.children[0])
    inner = tree.resolve(assignment.children[1])
    target.kind.var?.should be_true
    target.name.should eq("value")
    inner.kind.if?.should be_true
    inner.children.size.should eq(3)
    tree.resolve(outer.children[2]).kind.nop?.should be_true

    postfix_start = source.rindex(" if true").not_nil!.to_i64
    assignment.span.start_byte.should eq(0)
    assignment.span.end_byte.should eq(postfix_start)
    assignment_rhs_if_text(result.revision, assignment.span).should eq(source[0...postfix_start])
    inner.span.start_byte.should eq(source.index("if true").not_nil!.to_i64)
    inner.span.end_byte.should eq(source.index("end if true").not_nil!.to_i64 + "end".bytesize)
    assignment_rhs_if_text(result.revision, inner.span).should eq("if true; 1; else; 2; end")
    tree.assignment_rhs_if_member?(inner.ref).should be_false
    tree.assignment_rhs_if_member?(outer.ref).should be_false
    outer.span.end_byte.should eq(source.bytesize.to_i64 - 1)
    assignment_rhs_if_text(result.revision, outer.span).should eq(source.rstrip('\n'))
  end

  it "preserves generic typed-FunctionDef value If wrappers and nested assignment branches" do
    sources = {
      "function-body-rhs" => <<-CRYSTAL,
        def choose(flag : Bool) : Int32
          value = if flag
            1
          else
            2
          end
          value
        end
        CRYSTAL
      "function-rhs-followed-by-addition" => <<-CRYSTAL,
        def choose() : Int32
          value = if true; 1; else; 2; end + 1
          value
        end
        CRYSTAL
      "wrapped-nested-assignment-arm" => <<-CRYSTAL,
        def choose(x : Int32) : Int32
          x = x - (if true
            value = if true
              1
            else
              2
            end
            value
          else
            x
          end)
          x
        end
        CRYSTAL
      "prefix-while-expression-before-later-value-if" => <<-CRYSTAL,
        def choose(flag : Bool) : Int32
          (while false
            0
          end)
          value = if flag
            1
          else
            2
          end
          value
        end
        CRYSTAL
    }

    sources.each do |label, source|
      result = assignment_rhs_if_parse(source, "legacy-function-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      value_ifs = tree.nodes.select(&.kind.if?)
      value_ifs.should_not be_empty
      value_ifs.each { |value_if| tree.assignment_rhs_if_member?(value_if.ref).should be_false }
    end
  end

  it "admits measured empty, multi-statement, elsif, Unless, and argument If forms" do
    empty_then_source = <<-CRYSTAL
      class AssignmentIfEmptyArmProbe
        def self.run(flag : Bool) : Int32
          value = if flag
          else
            1
          end
        end
      end
      CRYSTAL
    empty_then = assignment_rhs_if_parse(empty_then_source, "empty-then-arm")
    empty_then.status.should eq(AdamasV2::ParseStatus::Complete), empty_then.issue.try(&.message)
    empty_then_tree = empty_then.tree.not_nil!
    empty_then_assignment = assignment_rhs_if_assignment(empty_then_tree)
    empty_then_if = assignment_rhs_if_assert_shape!(
      empty_then, empty_then_assignment, "value", expected_proc_member: false
    )
    tree = empty_then_tree
    tree.resolve(empty_then_if.children[1]).kind.nop?.should be_true
    tree.resolve(empty_then_if.children[2]).integer_literal.not_nil!.value.should eq(1_i64)

    multiple_source = <<-CRYSTAL
      class AssignmentIfMultipleArmProbe
        def self.run(flag : Bool) : Int32
          value = if flag
            1
            2
          else
            3
          end
        end
      end
      CRYSTAL
    multiple = assignment_rhs_if_parse(multiple_source, "multiple-then-expressions")
    multiple.status.should eq(AdamasV2::ParseStatus::Complete), multiple.issue.try(&.message)
    multiple_tree = multiple.tree.not_nil!
    multiple_if = assignment_rhs_if_assert_shape!(
      multiple, assignment_rhs_if_assignment(multiple_tree), "value", expected_proc_member: false
    )
    multiple_then = multiple_tree.resolve(multiple_if.children[1])
    multiple_then.kind.expressions?.should be_true
    multiple_then.children.size.should eq(2)
    multiple_tree.resolve(multiple_then.children[0]).integer_literal.not_nil!.value.should eq(1_i64)
    multiple_tree.resolve(multiple_then.children[1]).integer_literal.not_nil!.value.should eq(2_i64)
    multiple_tree.resolve(multiple_if.children[2]).integer_literal.not_nil!.value.should eq(3_i64)

    elsif_source = <<-CRYSTAL
      class AssignmentIfElsifArmProbe
        def self.run(flag : Bool, other : Bool) : Int32
          value = if flag
            1
          elsif other
            2
          else
            3
          end
        end
      end
      CRYSTAL
    elsif_result = assignment_rhs_if_parse(elsif_source, "elsif-arm")
    elsif_result.status.should eq(AdamasV2::ParseStatus::Complete), elsif_result.issue.try(&.message)
    elsif_tree = elsif_result.tree.not_nil!
    elsif_outer = assignment_rhs_if_assert_shape!(
      elsif_result, assignment_rhs_if_assignment(elsif_tree), "value", expected_proc_member: false
    )
    elsif_nested = elsif_tree.resolve(elsif_outer.children[2])
    elsif_nested.kind.if?.should be_true
    elsif_chain = [elsif_outer, elsif_nested]
    elsif_chain.each do |member|
      elsif_tree.assignment_rhs_if_member?(member.ref).should be_false
      elsif_tree.if_chain_member?(member.ref).should be_true
      member_end = member.end_span.not_nil!
      root_end = elsif_outer.end_span.not_nil!
      member_end.start_byte.should eq(root_end.start_byte)
      member_end.end_byte.should eq(root_end.end_byte)
      assignment_rhs_if_text(elsif_result.revision, member_end).should eq("end")
    end
    elsif_nested.children.size.should eq(3)
    elsif_tree.resolve(elsif_nested.children[0]).name.should eq("other")
    elsif_tree.resolve(elsif_nested.children[1]).integer_literal.not_nil!.value.should eq(2_i64)
    elsif_tree.resolve(elsif_nested.children[2]).integer_literal.not_nil!.value.should eq(3_i64)

    unless_source = <<-CRYSTAL
      class AssignmentIfUnlessValueProbe
        def self.run(flag : Bool) : Int32
          value = unless flag
            1
          else
            2
          end
        end
      end
      CRYSTAL
    unless_result = assignment_rhs_if_parse(unless_source, "unless-value")
    unless_result.status.should eq(AdamasV2::ParseStatus::Complete), unless_result.issue.try(&.message)
    unless_tree = unless_result.tree.not_nil!
    unless_assignment = unless_tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 && unless_tree.resolve(node.children[0]).name == "value"
    end.not_nil!
    unless_value = unless_tree.resolve(unless_assignment.children[1])
    unless_value.kind.unless?.should be_true
    unless_value.children.size.should eq(3)
    unless_tree.resolve(unless_value.children[0]).name.should eq("flag")
    unless_tree.resolve(unless_value.children[1]).integer_literal.not_nil!.value.should eq(1_i64)
    unless_tree.resolve(unless_value.children[2]).integer_literal.not_nil!.value.should eq(2_i64)
    unless_tree.assignment_rhs_if_member?(unless_value.ref).should be_false

    call_source = <<-CRYSTAL
      class AssignmentIfArgumentProbe
        def self.take(value : Int32) : Int32
          value
        end

        def self.run(flag : Bool) : Int32
          take(if flag
            1
          else
            2
          end)
        end
      end
      CRYSTAL
    call_result = assignment_rhs_if_parse(call_source, "call-argument")
    call_result.status.should eq(AdamasV2::ParseStatus::Complete), call_result.issue.try(&.message)
    call_tree = call_result.tree.not_nil!
    call = call_tree.nodes.find { |node| node.kind.call? && node.name == "take" }.not_nil!
    call.children.size.should eq(1)
    argument = call_tree.resolve(call.children[0])
    argument.kind.if?.should be_true
    call_tree.assignment_rhs_if_member?(argument.ref).should be_false
    call_tree.resolve(argument.children[1]).integer_literal.not_nil!.value.should eq(1_i64)
    call_tree.resolve(argument.children[2]).integer_literal.not_nil!.value.should eq(2_i64)
  end

  it "admits an assignment-RHS If followed by an operator in its enclosing expression" do
    source = <<-CRYSTAL
      class AssignmentIfTrailingOperatorProbe
        def self.run(flag : Bool) : Int32
          value = if flag
            1
          else
            2
          end + 3
        end
      end
      CRYSTAL
    result = assignment_rhs_if_parse(source, "assignment-rhs-if-plus-three")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    assignment = tree.nodes.find do |node|
      node.kind.assign? && node.children.size == 2 &&
        tree.resolve(node.children[0]).kind.var? &&
        tree.resolve(node.children[0]).name == "value"
    end.not_nil!
    target = tree.resolve(assignment.children[0])
    target.name.should eq("value")
    rhs = tree.resolve(assignment.children[1])
    rhs.kind.call?.should be_true
    rhs.call_form.should eq(AdamasV2::CallForm::Operator)
    rhs.name.should eq("+")
    rhs.children.size.should eq(2)
    value_if = tree.resolve(rhs.children[0])
    value_if.kind.if?.should be_true
    value_if.children.size.should eq(3)
    tree.assignment_rhs_if_member?(value_if.ref).should be_false
    tree.resolve(value_if.children[0]).name.should eq("flag")
    tree.resolve(value_if.children[1]).integer_literal.not_nil!.value.should eq(1_i64)
    tree.resolve(value_if.children[2]).integer_literal.not_nil!.value.should eq(2_i64)
    three = tree.resolve(rhs.children[1])
    three.integer_literal.not_nil!.value.should eq(3_i64)
    assignment_rhs_if_text(result.revision, target.span).should eq("value")
    value_if_start = source.index("if flag").not_nil!.to_i64
    operator_start = source.index("end + 3").not_nil!.to_i64
    value_if.span.start_byte.should eq(value_if_start)
    value_if.span.end_byte.should eq(operator_start + "end".bytesize.to_i64)
    rhs.span.start_byte.should eq(value_if_start)
    rhs.span.end_byte.should eq(operator_start + "end + 3".bytesize.to_i64)
    assignment.span.start_byte.should eq(source.index("value =").not_nil!.to_i64)
    assignment.span.end_byte.should eq(rhs.span.end_byte)
    assignment_rhs_if_text(result.revision, value_if.span).should start_with("if flag")
    assignment_rhs_if_text(result.revision, value_if.span).should end_with("end")
    assignment_rhs_if_text(result.revision, rhs.span).should start_with("if flag")
    assignment_rhs_if_text(result.revision, rhs.span).should end_with("end + 3")
    assignment_rhs_if_text(result.revision, assignment.span).should start_with("value = if flag")
    assignment_rhs_if_text(result.revision, assignment.span).should end_with("end + 3")
  end

  it "keeps typed-fun and parameter-default owner boundaries refused" do
    sources = {
      "fun-definition" => <<-CRYSTAL,
        fun assignment_if_probe(flag : Bool) : Int32
          value = if flag
            1
          else
            2
          end
        end
        CRYSTAL
      "parameter-default" => <<-CRYSTAL,
        class AssignmentIfDefaultProbe
          def self.run(flag : Bool, value : Int32 = if flag
              1
            else
              2
            end) : Int32
            value
          end
        end
        CRYSTAL
    }

    sources.each do |label, source|
      result = assignment_rhs_if_fail(source, "out-of-scope-#{label}")
      result.issue.should_not be_nil, label
    end
  end

  it "charges exact node and full-AST depth limits for nested value-If nodes" do
    source = File.read(File.join(__DIR__, "fixtures", "parser_source_span_assignment_rhs_if", "nested_class.cr"))
    baseline = assignment_rhs_if_parse(source, "budget-baseline")
    baseline.status.should eq(AdamasV2::ParseStatus::Complete), baseline.issue.try(&.message)
    tree = baseline.tree.not_nil!
    exact_depth = assignment_rhs_if_depth(tree, tree.root)

    exact = assignment_rhs_if_parse(
      source,
      "budget-exact",
      AdamasV2::ParseBudget.new(max_nesting: 128, max_nodes: tree.nodes.size.to_i32, max_ast_depth: exact_depth)
    )
    exact.status.should eq(AdamasV2::ParseStatus::Complete), exact.issue.try(&.message)

    node_limited = assignment_rhs_if_parse(
      source,
      "budget-node-minus-one",
      AdamasV2::ParseBudget.new(max_nesting: 128, max_nodes: tree.nodes.size.to_i32 - 1, max_ast_depth: exact_depth)
    )
    node_limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    node_limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NodeLimit)
    node_limited.tree.should be_nil
    node_limited.root.should be_nil

    depth_limited = assignment_rhs_if_parse(
      source,
      "budget-depth-minus-one",
      AdamasV2::ParseBudget.new(max_nesting: 128, max_nodes: tree.nodes.size.to_i32, max_ast_depth: exact_depth - 1)
    )
    depth_limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    depth_limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::AstDepthLimit)
    depth_limited.tree.should be_nil
    depth_limited.root.should be_nil
  end

  it "uses the configured nesting budget without imposing a lower value-If depth ceiling" do
    control_depth = 132
    source = String.build do |io|
      io << "class DeepBudgetAssignmentIfProbe\n"
      io << "  def self.run(flag : Bool) : Int32\n"
      io << "    value = "
      control_depth.times { io << "if flag\n" }
      io << "1\n"
      control_depth.times do
        io << "else\n"
        io << "2\n"
        io << "end\n"
      end
      io << "  end\n"
      io << "end\n"
    end

    enlarged = assignment_rhs_if_parse(
      source,
      "nesting-over-default-with-larger-budget",
      AdamasV2::ParseBudget.new(max_nesting: 256, max_nodes: 100_000, max_ast_depth: 512)
    )
    enlarged.status.should eq(AdamasV2::ParseStatus::Complete), enlarged.issue.try(&.message)
    enlarged_tree = enlarged.tree.not_nil!
    enlarged_tree.nodes.count do |node|
      node.kind.if? && enlarged_tree.assignment_rhs_if_member?(node.ref)
    end.should eq(control_depth)

    limited = assignment_rhs_if_parse(
      source,
      "nesting-over-default-with-default-budget",
      AdamasV2::ParseBudget.new(max_nesting: 128, max_nodes: 100_000, max_ast_depth: 512)
    )
    limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    limited.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::NestingLimit)
    limited.tree.should be_nil
    limited.root.should be_nil
  end
end
