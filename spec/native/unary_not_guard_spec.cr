require "spec"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private def unary_not_guard_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("unary-not-native-guard", "mem://unary-not-native-guard/#{label}", "root"),
    source.to_slice
  )
end

private def unary_not_guard_output(label : String) : String
  temporary = ENV["TMPDIR"]? || "/private/tmp"
  File.join(temporary, "unary-not-native-guard-#{Process.pid}-#{label}")
end

describe "unary Not native guard" do
  it "keeps an owned Not ref outside the scalar lowerer" do
    source = "!true\n"
    revision = unary_not_guard_revision(source, "direct-lowering")
    parsed = AdamasV2::Parser.new(revision).parse

    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    not_nodes = tree.nodes.select { |node| node.kind.to_s == "Not" }
    not_nodes.size.should eq(1)
    not_node = not_nodes.first

    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [not_node.ref],
      not_node.span
    )
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
    rejected_span.validate_for!(revision)
    rejected_span.start_byte.should eq(not_node.span.start_byte)
    rejected_span.end_byte.should eq(not_node.span.end_byte)
  end

  it "keeps whole-unit compilation artifact-free for syntax-only Not" do
    source = "!true\n"
    revision = unary_not_guard_revision(source, "whole-unit-artifact-free")
    output = unary_not_guard_output("whole-unit-artifact-free")
    File.exists?(output).should be_false

    result = AdamasV2::NativeSliceCompiler.new(
      AdamasV2::SpecSupport.toolchain_manifest_path
    ).compile(
      revision,
      output,
      "aarch64-apple-darwin25.6.0",
      "debug",
      true
    )

    result.success?.should be_false
    result.executable_path.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  end
end
