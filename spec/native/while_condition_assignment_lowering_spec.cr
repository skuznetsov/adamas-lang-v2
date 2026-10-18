require "spec"
require "../../src/adamas_v2"

private def while_condition_assignment_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("while-condition-assignment-native-#{label}", "mem://while-condition-assignment-native/#{label}", "root"),
    source.to_slice
  )
end

describe "While-condition assignment scalar lowering boundary" do
  it "lowers a same-type assignment to a prebound Bool slot in the condition" do
    source = <<-CRYSTAL
      class WhileConditionAssignmentLoweringProbe
        def run(flag : Bool) : Bool
          while flag = false
            flag
          end
        end
      end
      CRYSTAL
    revision = while_condition_assignment_native_revision(source, "prebound-bool")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    syntax_tree = parsed.tree.not_nil!
    loop_node = syntax_tree.nodes.find(&.kind.while?).not_nil!
    method = syntax_tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    signature = syntax_tree.resolve(method.children.first)
    parameter = syntax_tree.resolve(signature.children.first)
    scalar_parameter = AdamasV2::ScalarParameter.new(
      "flag",
      AdamasV2::ScalarValueType::Bool,
      parameter.name_span.not_nil!,
      parameter.ref
    )

    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      syntax_tree,
      [loop_node.ref],
      loop_node.span,
      [scalar_parameter]
    )
    lowered.success?.should be_true, lowered.diagnostic.try(&.message)
    scalar_tree = lowered.tree.not_nil!
    scalar_root = scalar_tree.resolve(scalar_tree.root)
    scalar_root.kind.should eq(AdamasV2::ScalarNodeKind::Sequence)
    scalar_root.children.size.should eq(1)
    scalar_loop = scalar_tree.resolve(scalar_root.children.first)
    scalar_loop.kind.should eq(AdamasV2::ScalarNodeKind::While)
    condition = scalar_tree.resolve(scalar_loop.children.first)
    condition.kind.should eq(AdamasV2::ScalarNodeKind::Assign)
    condition.local_slot.should eq(0)
    condition.name.should eq("flag")
    scalar_tree.value_type(condition.ref).should eq(AdamasV2::ScalarValueType::Bool)
    body = scalar_tree.resolve(scalar_loop.children.last)
    body.kind.should eq(AdamasV2::ScalarNodeKind::LocalRead)
    body.local_slot.should eq(condition.local_slot)
    scalar_tree.local_names.should eq(["flag"])
    scalar_tree.local_types.should eq([AdamasV2::ScalarValueType::Bool])
  end

  it "refuses a fresh condition local during control lowering without a scalar tree" do
    source = <<-CRYSTAL
      class WhileConditionAssignmentFreshLocalProbe
        def run : Bool
          while fresh = true
            fresh
          end
        end
      end
      CRYSTAL
    revision = while_condition_assignment_native_revision(source, "fresh-local")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    syntax_tree = parsed.tree.not_nil!
    loop_node = syntax_tree.nodes.find(&.kind.while?).not_nil!
    assignment = syntax_tree.resolve(loop_node.children.first)

    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      syntax_tree,
      [loop_node.ref],
      loop_node.span
    )
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("fresh locals inside a control expression are outside this slice")
    range = diagnostic.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(assignment.span.start_byte)
    range.end_byte.should eq(assignment.span.end_byte)
    String.new(revision.bytes[range.start_byte.to_i...range.end_byte.to_i]).should eq("fresh = true")
  end
end
