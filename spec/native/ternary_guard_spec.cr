require "../spec_helper"
require "file_utils"
require "../support/toolchain_manifest"

private TERNARY_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private TERNARY_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def ternary_native_output(label : String) : String
  temporary = ENV["TMPDIR"]? || "/private/tmp"
  File.join(temporary, "ternary-native-guard-#{Process.pid}-#{label}")
end

private def ternary_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("ternary-native-guard", "mem://ternary-native-guard/#{label}", "root"),
    source.to_slice
  )
end

describe "Ternary native refusal guard" do
  it "returns typed UnsupportedSyntax without publishing scalar IR or a partial tree" do
    source = "true ? 1 : 2\n"
    revision = ternary_native_revision(source, "scalar-lowering")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    ternary = tree.nodes.find(&.kind.ternary?).not_nil!

    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree, [ternary.ref], ternary.span
    )
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
    rejected_span.validate_for!(revision)
    rejected_span.start_byte.should eq(ternary.span.start_byte)
    rejected_span.end_byte.should eq(ternary.span.end_byte)
  end

  it "keeps syntax-only ternary compilation artifact-free" do
    owned_output : String? = nil
    source = "true ? 1 : 2\n"
    revision = ternary_native_revision(source, "native-compile")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    ternary = parsed.tree.not_nil!.nodes.find(&.kind.ternary?).not_nil!
    output = ternary_native_output("whole-unit")
    (File.exists?(output) || File.symlink?(output)).should be_false
    owned_output = output

    result = AdamasV2::NativeSliceCompiler.new(TERNARY_NATIVE_MANIFEST).compile(
      revision, output, TERNARY_NATIVE_TARGET, "debug", true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
    rejected_span.validate_for!(revision)
    rejected_span.start_byte.should eq(ternary.span.start_byte)
    rejected_span.end_byte.should eq(ternary.span.end_byte)
    File.exists?(output).should be_false
    sidecars = File.join(
      File.dirname(output),
      ".#{File.basename(output)}.adamas-native-#{Process.pid}-*"
    )
    Dir.glob(sidecars).should be_empty
  ensure
    if path = owned_output
      if File.exists?(path) || File.symlink?(path)
        FileUtils.rm_rf(path)
      end
    end
  end
end
