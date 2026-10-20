require "../spec_helper"

private def while_condition_assignment_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("while-condition-assignment-#{label}", "mem://while-condition-assignment/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def while_condition_assignment_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def while_condition_assignment_node(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find(&.kind.while?).not_nil!
end

private def while_condition_assignment_rebase(
  tree : AdamasV2::SyntaxTree,
  source : String,
) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "while-condition-assignment-source-forgery")
  span_for = ->(span : AdamasV2::SourceSpan) {
    AdamasV2::SourceSpan.new(revision, span.start_byte, span.end_byte)
  }
  refs = tree.nodes.map_with_index { |_, index| AdamasV2::NodeRef.new(arena, index.to_i64) }
  nodes = tree.nodes.map_with_index do |node, index|
    parameters = node.block_parameters.map do |parameter|
      AdamasV2::BlockParameterMetadata.new(parameter.name, span_for.call(parameter.name_span))
    end
    AdamasV2::SyntaxNode.new(
      refs[index],
      node.kind,
      span_for.call(node.span),
      node.name,
      node.value,
      node.children.map { |child| refs[child.index.to_i32] },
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
  AdamasV2::SyntaxTree.new(revision, arena, refs[tree.root.index.to_i32], nodes)
end

describe "plain local assignment in a While condition" do
  it "introduces a condition local visible in the loop body and after the loop" do
    source = <<-CRYSTAL
      class WhileConditionAssignmentProbe
        def run : Bool
          while selected = true
            selected
          end
          selected
        end
      end
      CRYSTAL
    result = while_condition_assignment_parse(source, "new-local")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    loop_node = while_condition_assignment_node(tree)
    condition, body = loop_node.children.map { |ref| tree.resolve(ref) }
    condition.kind.assign?.should be_true
    target, value = condition.children.map { |ref| tree.resolve(ref) }
    target.kind.var?.should be_true
    target.name.should eq("selected")
    value.kind.bool_literal?.should be_true
    while_condition_assignment_text(result.revision, condition.span).should eq("selected = true")
    body.kind.var?.should be_true
    body.name.should eq("selected")

    reads = tree.nodes.select { |node| node.kind.var? && node.name == "selected" && node.ref != target.ref }
    reads.size.should eq(2)
    reads.map { |node| while_condition_assignment_text(result.revision, node.span) }.should eq(["selected", "selected"])
  end

  it "updates a pre-bound local through the existing Assign shape" do
    source = <<-CRYSTAL
      class WhileConditionAssignmentExistingProbe
        def run : Bool
          flag = true
          while flag = false
            flag
          end
          flag
        end
      end
      CRYSTAL
    result = while_condition_assignment_parse(source, "existing-local")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    loop_node = while_condition_assignment_node(tree)
    condition = tree.resolve(loop_node.children.first)
    condition.kind.assign?.should be_true
    target, value = condition.children.map { |ref| tree.resolve(ref) }
    target.kind.var?.should be_true
    target.name.should eq("flag")
    value.kind.bool_literal?.should be_true
    while_condition_assignment_text(result.revision, condition.span).should eq("flag = false")
    body = tree.resolve(loop_node.children.last)
    body.kind.var?.should be_true
    body.name.should eq("flag")
    tree.nodes.any? { |node| node.kind.var? && node.name == "flag" && node.span.start_byte > loop_node.span.end_byte }.should be_true

    self_read_source = <<-CRYSTAL
      class WhileConditionAssignmentSelfReadProbe
        def run(flag : Bool) : Bool
          while flag = flag
            flag
          end
        end
      end
      CRYSTAL
    self_read = while_condition_assignment_parse(self_read_source, "prebound-self-read")
    self_read.status.should eq(AdamasV2::ParseStatus::Complete), self_read.issue.try(&.message)
    self_read_tree = self_read.tree.not_nil!
    self_read_condition = self_read_tree.resolve(while_condition_assignment_node(self_read_tree).children.first)
    self_read_condition.kind.assign?.should be_true
    self_read_target, self_read_value = self_read_condition.children.map { |ref| self_read_tree.resolve(ref) }
    self_read_target.kind.var?.should be_true
    self_read_target.name.should eq("flag")
    self_read_value.kind.var?.should be_true
    self_read_value.name.should eq("flag")
    while_condition_assignment_text(self_read.revision, self_read_condition.span).should eq("flag = flag")
  end

  it "preserves the typed direct-self method parameter context" do
    source = <<-CRYSTAL
      class WhileConditionAssignmentSelfProbe
        def self.run(flag : Bool) : Bool
          while flag = false
            flag
          end
        end
      end
      CRYSTAL
    result = while_condition_assignment_parse(source, "direct-self-parameter")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    method.children.size.should eq(3)
    receiver = tree.resolve(method.children[0])
    receiver.kind.method_self_receiver?.should be_true
    receiver.value.should eq("self")
    signature = tree.resolve(method.children[1])
    signature.kind.method_signature?.should be_true
    parameter = tree.resolve(signature.children.first)
    parameter.kind.method_parameter?.should be_true
    parameter.name.should eq("flag")
    body = tree.resolve(method.children[2])
    body.kind.method_body?.should be_true
    condition = tree.resolve(while_condition_assignment_node(tree).children.first)
    condition.kind.assign?.should be_true
    assignment_target = tree.resolve(condition.children.first)
    assignment_target.kind.var?.should be_true
    assignment_target.name.should eq(parameter.name)
  end

  it "keeps ordinary non-assignment While conditions on their existing route" do
    source = <<-CRYSTAL
      class WhileConditionAssignmentControlProbe
        def run(flag : Bool) : Bool
          while flag
            flag = false
          end
          flag
        end
      end
      CRYSTAL
    result = while_condition_assignment_parse(source, "ordinary-condition")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    condition = tree.resolve(while_condition_assignment_node(tree).children.first)
    condition.kind.var?.should be_true
    condition.name.should eq("flag")
  end

  it "retains self-initialization rejection for a new condition local" do
    source = <<-CRYSTAL
      class WhileConditionAssignmentSelfInitProbe
        def run : Bool
          while fresh = fresh
            true
          end
        end
      end
      CRYSTAL
    result = while_condition_assignment_parse(source, "self-initialization")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.tree.should be_nil
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::SelfInitialization)
  end

  it "admits an instance-variable assignment in an existing While condition" do
    source = "class C\n  def run : Bool\n    while @flag = false\n      true\n    end\n  end\nend\n"
    result = while_condition_assignment_parse(source, "instance-variable-target")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    loop_node = while_condition_assignment_node(tree)
    condition = tree.resolve(loop_node.children.first)
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    target, value = condition.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::InstanceVariable)
    target.name.should eq("@flag")
    value.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    while_condition_assignment_text(result.revision, condition.span).should eq("@flag = false")
    tree.resolve(loop_node.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
  end

  it "publishes a parenthesized assignment in a While condition" do
    source = "class C\n  def run : Bool\n    while (flag = true)\n      flag\n    end\n  end\nend\n"
    result = while_condition_assignment_parse(source, "parenthesized-assignment")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    loop_node = while_condition_assignment_node(tree)
    condition, body = loop_node.children.map { |ref| tree.resolve(ref) }
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    condition.span.start_byte.should eq(35)
    condition.span.end_byte.should eq(48)
    while_condition_assignment_text(result.revision, condition.span).should eq("(flag = true)")

    assignment = tree.resolve(condition.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    assignment.span.start_byte.should eq(36)
    assignment.span.end_byte.should eq(47)
    while_condition_assignment_text(result.revision, assignment.span).should eq("flag = true")
    target, value = assignment.children.map { |ref| tree.resolve(ref) }
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("flag")
    target.span.start_byte.should eq(36)
    target.span.end_byte.should eq(40)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    value.value.should eq("true")
    value.span.start_byte.should eq(43)
    value.span.end_byte.should eq(47)

    body.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    body.name.should eq("flag")
    body.span.start_byte.should eq(55)
    body.span.end_byte.should eq(59)
    loop_node.span.start_byte.should eq(29)
    loop_node.span.end_byte.should eq(67)
    while_condition_assignment_text(result.revision, loop_node.span).should eq("while (flag = true)\n      flag\n    end")
  end

  it "preserves compound assignment to a pre-bound local in the While condition" do
    source = <<-CRYSTAL
      class WhileConditionAssignmentCompoundPreservationProbe
        def run(count : Int32) : Int32
          while count += 1
            count
          end
        end
      end
      CRYSTAL
    result = while_condition_assignment_parse(source, "prebound-compound")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    loop_node = while_condition_assignment_node(tree)
    condition = tree.resolve(loop_node.children.first)
    condition.kind.op_assign?.should be_true
    target, value = condition.children.map { |ref| tree.resolve(ref) }
    target.kind.var?.should be_true
    target.name.should eq("count")
    value.kind.number_literal?.should be_true
    condition.name.should eq("+")
    operator_span = condition.name_span.not_nil!
    while_condition_assignment_text(result.revision, operator_span).should eq("+=")
    while_condition_assignment_text(result.revision, condition.span).should eq("count += 1")
    body = tree.resolve(loop_node.children.last)
    body.kind.var?.should be_true
    body.name.should eq("count")
  end

  it "does not inherit postfix If or Unless handling for the assignment RHS" do
    fixtures = {
      "postfix if"     => "class C\n  def run : Bool\n    while flag = false if true\n      flag\n    end\n  end\nend\n",
      "postfix unless" => "class C\n  def run : Bool\n    while flag = false unless false\n      flag\n    end\n  end\nend\n",
    }
    fixtures.each do |label, source|
      result = while_condition_assignment_parse(source, label)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), label
      result.tree.should be_nil, label
    end
  end

  it "rejects a rebased assignment whose source no longer contains its operator" do
    source = "class C\n  def run : Bool\n    while flag = true\n      flag\n    end\n  end\nend\n"
    result = while_condition_assignment_parse(source, "operator-rebase")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!

    operator = source.index("flag = true").not_nil!.to_i + "flag ".bytesize
    bytes = source.to_slice.dup
    bytes[operator] = '>'.ord.to_u8
    forged_source = String.new(bytes)
    expect_raises(ArgumentError) do
      while_condition_assignment_rebase(tree, forged_source)
    end
  end
end
