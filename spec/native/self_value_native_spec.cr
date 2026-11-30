require "file_utils"
require "../spec_helper"
require "../support/toolchain_manifest"

private SELF_VALUE_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private SELF_VALUE_NATIVE_TARGET = "aarch64-apple-darwin25.6.0"

private def self_value_native_output_directory(label : String) : String
  temporary = ENV["TMPDIR"]? || "/private/tmp"
  File.join(temporary, "adamas-native-self-value-#{Process.pid}-#{label}")
end

describe "native refusal for the self expression value" do
  it "keeps the syntax tree but refuses self before local-slot lookup" do
    source = "self\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("self-value-native", "mem://self-value-native/root-value", "root"),
      source.to_slice
    )
    output_directory = self_value_native_output_directory("self-value-refusal")
    output_directory_owned = false
    Dir.mkdir(output_directory)
    output_directory_owned = true
    output = File.join(output_directory, "output")
    File.exists?(output).should be_false
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    self_value = tree.nodes.find { |node| node.kind.var? && node.name == "self" }
    self_value.should_not be_nil
    lowered = AdamasV2::ScalarLowerer.new(revision).lower(tree)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    lower_diagnostic = lowered.diagnostic.not_nil!
    lower_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    lower_diagnostic.message.should eq("self receiver values are outside native scalar lowering")
    lower_diagnostic.range.should eq(self_value.not_nil!.span)
    result = AdamasV2::NativeSliceCompiler.new(SELF_VALUE_NATIVE_MANIFEST).compile(
      revision,
      output,
      SELF_VALUE_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("self receiver values are outside native scalar lowering")
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    reported_span = diagnostic.range.as(AdamasV2::SourceSpan)
    reported_span.validate_for!(revision)
    reported_span.start_byte.should eq(self_value.not_nil!.span.start_byte)
    reported_span.end_byte.should eq(self_value.not_nil!.span.end_byte)
    File.exists?(output).should be_false
    Dir.glob(File.join(output_directory, ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    if directory = output_directory
      FileUtils.rm_rf(directory) if output_directory_owned && File.exists?(directory)
    end
  end
end
