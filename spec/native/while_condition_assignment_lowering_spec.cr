require "spec"
require "../../src/adamas_v2"

private def while_condition_assignment_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("while-condition-assignment-native-#{label}", "mem://while-condition-assignment-native/#{label}", "root"),
    source.to_slice
  )
end

describe "Scalar loop lowering boundary" do
  it "locates an empty body at its source loop, including when selected directly" do
    loop_source = "while 2 < 3\n  end"
    source = "# café\nwhile 1 < 2\n  #{loop_source}\nend\n"
    revision = while_condition_assignment_native_revision(source, "empty-nested-loop")
    parsed = AdamasV2::Parser.new(revision, language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    syntax_tree = parsed.tree.not_nil!
    inner_loop = syntax_tree.nodes.find { |node| node.kind.while? && node.ref != syntax_tree.root }.not_nil!
    empty_body = syntax_tree.resolve(inner_loop.children.last)
    empty_body.kind.nop?.should be_true
    lowerer = AdamasV2::ScalarLowerer.new(revision)

    normal = lowerer.lower(syntax_tree)
    selected = lowerer.lower_roots(syntax_tree, [empty_body.ref], empty_body.span)
    {normal, selected}.each do |lowered|
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("empty while bodies are outside the native scalar slice")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.validate_for!(revision)
      span.start_byte.should eq(source.byte_index(loop_source).not_nil!)
      span.end_byte.should eq(span.start_byte + loop_source.bytesize)
    end
  end

  it "checks the condition type before rejecting an empty body" do
    source = "while 1_u64\nend\n"
    revision = while_condition_assignment_native_revision(source, "empty-loop-invalid-condition")
    parsed = AdamasV2::Parser.new(revision, language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    lowered = AdamasV2::ScalarLowerer.new(revision).lower(parsed.tree.not_nil!)
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
    diagnostic.message.should eq("while conditions must be Bool or Int32")
  end

  {"empty" => "until false\nend", "nonempty" => "until true\n  1\nend"}.each do |label, loop_source|
    it "locates an unsupported #{label} until at its source loop" do
      source = "# café\n#{loop_source}\n"
      revision = while_condition_assignment_native_revision(source, "#{label}-until")
      parsed = AdamasV2::Parser.new(revision, language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

      lowered = AdamasV2::ScalarLowerer.new(revision).lower(parsed.tree.not_nil!)
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("until loops are outside the native scalar slice")
      span = diagnostic.range.as(AdamasV2::SourceSpan)
      span.validate_for!(revision)
      span.start_byte.should eq(source.byte_index(loop_source).not_nil!)
      span.end_byte.should eq(span.start_byte + loop_source.bytesize)
    end
  end

  it "still lowers an empty source as an empty sequence" do
    revision = while_condition_assignment_native_revision("# only a comment\n", "empty-source")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    syntax_tree = parsed.tree.not_nil!
    syntax_tree.resolve(syntax_tree.root).kind.nop?.should be_true

    lowered = AdamasV2::ScalarLowerer.new(revision).lower(syntax_tree)
    lowered.success?.should be_true, lowered.diagnostic.try(&.message)
    lowered.tree.not_nil!.result_type.should eq(AdamasV2::ScalarValueType::NoValue)
  end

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
