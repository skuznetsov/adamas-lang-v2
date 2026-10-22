require "spec"
require "../../src/adamas_v2"

private def expect_native_range_refusal(source : String, label : String) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("range-native-guard", "mem://range-native-guard/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  syntax = tree.resolve(tree.root)
  syntax.kind.should eq(AdamasV2::SyntaxNodeKind::RangeLiteral)

  scalar = AdamasV2::ScalarLowerer.new(revision).lower(tree)
  scalar.success?.should be_false
  scalar.tree.should be_nil
  scalar_diagnostic = scalar.diagnostic.not_nil!
  scalar_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  scalar_diagnostic.range.should be_a(AdamasV2::SourceSpan)
  scalar_span = scalar_diagnostic.range.as(AdamasV2::SourceSpan)
  scalar_span.validate_for!(revision)
  scalar_span.start_byte.should eq(syntax.span.start_byte)
  scalar_span.end_byte.should eq(syntax.span.end_byte)

  program = AdamasV2::ScalarProgramLowerer.new(revision, tree, parse_result: parsed).lower
  program.success?.should be_false
  program.program.should be_nil
  program_diagnostic = program.diagnostic.not_nil!
  program_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  program_diagnostic.range.should be_a(AdamasV2::SourceSpan)
  program_span = program_diagnostic.range.as(AdamasV2::SourceSpan)
  program_span.validate_for!(revision)
  program_span.start_byte.should eq(syntax.span.start_byte)
  program_span.end_byte.should eq(syntax.span.end_byte)
end

private def expect_native_indexed_range_refusal(source : String, label : String, target_kind : String) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("range-native-guard", "mem://range-native-guard/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  target = case target_kind
           when "index read"
             tree.nodes.find { |node| node.kind.call? && node.call_form.try(&.index_read?) == true }
           when "index write"
             tree.nodes.find { |node| node.kind.call? && node.call_form.try(&.index_write?) == true }
           else
             fail "unknown indexed range target kind: #{target_kind}"
           end
  target = target.not_nil!
  range = tree.nodes.find do |node|
    node.kind.range_literal? &&
      target.span.start_byte <= node.span.start_byte &&
      node.span.end_byte <= target.span.end_byte
  end
  range.should_not be_nil, "#{label} did not contain a source-owned range"

  lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [target.ref], target.span)
  lowered.success?.should be_false
  lowered.tree.should be_nil
  diagnostic = lowered.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  diagnostic.range.should be_a(AdamasV2::SourceSpan)
  rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
  rejected_span.validate_for!(revision)
  rejected_span.start_byte.should eq(target.span.start_byte)
  rejected_span.end_byte.should eq(target.span.end_byte)
end

private def expect_indexed_op_assignment_refusal(source : String, label : String, helper_rhs : Bool = false) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("range-native-guard", "mem://range-native-guard/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  parsed.issue.should be_nil
  tree = parsed.tree.not_nil!
  assignment = tree.nodes.find(&.kind.op_assign?).not_nil!
  assignment.name.should eq("+")
  assignment.children.size.should eq(2)
  target = tree.resolve(assignment.children.first)
  target.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
  target.call_form.should eq(AdamasV2::CallForm::IndexRead)
  target.name.should eq("[]")
  target.children.size.should eq(2)
  if helper_rhs
    rhs = tree.resolve(assignment.children.last)
    rhs.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    rhs.name.should eq("helper")
  end

  lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [assignment.ref], assignment.span)
  lowered.success?.should be_false
  lowered.tree.should be_nil
  diagnostic = lowered.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  diagnostic.range.should be_a(AdamasV2::SourceSpan)
  rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
  rejected_span.validate_for!(revision)
  rejected_span.start_byte.should eq(assignment.span.start_byte)
  rejected_span.end_byte.should eq(assignment.span.end_byte)
end

describe "range expression native lowering guard" do
  it "refuses inclusive range syntax before constructing scalar IR" do
    expect_native_range_refusal("1..2\n", "inclusive")
  end

  it "refuses exclusive range syntax before constructing scalar IR" do
    expect_native_range_refusal("1...2\n", "exclusive")
  end

  it "keeps indexed reads with range subscripts outside scalar IR" do
    expect_native_indexed_range_refusal("items[1..2]\n", "indexed-read", "index read")
  end

  it "keeps indexed writes with range subscripts outside scalar IR" do
    source = "class RangeNativeIndexWrite\n  def write(items : Array(Int32), lower : Int32, upper : Int32, value : Int32)\n    items[lower...upper] = value\n  end\nend\n"
    expect_native_indexed_range_refusal(source, "indexed-write", "index write")
  end

  it "refuses indexed OpAssign roots before lowering unsupported values" do
    range_source = "class RangeNativeIndexRangeOpAssign\n  def write(items : Array(Int32), lower : Int32, upper : Int32, value : Int32)\n    items[lower...upper] += value\n  end\nend\n"
    scalar_source = "class RangeNativeIndexScalarOpAssign\n  def write(items : Array(Int32), value : Int32)\n    items[1] += value\n  end\nend\n"
    helper_source = "class RangeNativeIndexHelperOpAssign\n  def write(items : Array(Int32))\n    items[1] += helper()\n  end\nend\n"
    expect_indexed_op_assignment_refusal(range_source, "indexed-range-op-assignment")
    expect_indexed_op_assignment_refusal(scalar_source, "indexed-scalar-op-assignment")
    expect_indexed_op_assignment_refusal(helper_source, "indexed-helper-op-assignment", helper_rhs: true)
  end
end
