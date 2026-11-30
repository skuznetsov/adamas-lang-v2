require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private VISIBILITY_MULTILINE_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private VISIBILITY_MULTILINE_NATIVE_FIXTURE  = File.expand_path("../frontend/fixtures/visibility_multiline_signature/project_nominal_snapshot_initialize.cr", __DIR__)
private VISIBILITY_MULTILINE_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def visibility_multiline_native_output : String
  temporary = ENV["TMPDIR"]? || "/private/tmp"
  File.join(temporary, "visibility-multiline-native-#{Process.pid}")
end

describe "visibility multiline signature native guard" do
  it "keeps a syntax-only wrapped constructor out of scalar publication" do
    source = File.read(VISIBILITY_MULTILINE_NATIVE_FIXTURE)
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("visibility-multiline-native", "mem://visibility-multiline-native/project-snapshot", "root"),
      source.to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "initialize" }.not_nil!
    tree.nodes.any? { |node| node.kind.visibility_modifier? && node.children == [method.ref] }.should be_true

    direct = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [method.ref], method.span)
    direct.success?.should be_false
    direct.tree.should be_nil
    direct.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    output = visibility_multiline_native_output
    FileUtils.rm_rf(output)
    File.exists?(output).should be_false
    compiled = AdamasV2::NativeSliceCompiler.new(VISIBILITY_MULTILINE_NATIVE_MANIFEST).compile(
      revision,
      output,
      VISIBILITY_MULTILINE_NATIVE_TARGET,
      "debug",
      true
    )
    compiled.success?.should be_false
    compiled.executable_path.should be_nil
    compiled.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end
end
