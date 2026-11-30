require "../spec_helper"
require "file_utils"
require "../support/toolchain_manifest"

private def unary_tilde_guard_revision(source : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("unary-tilde-native-guard", "mem://unary-tilde-native-guard", "root"),
    source.to_slice
  )
end

private def unary_tilde_guard_workspace : String
  File.join(File.realpath(Dir.tempdir), "adamas-unary-tilde-native-guard-#{Process.pid}")
end

describe "unary tilde native guard" do
  it "keeps syntax-only unary complement outside native lowering without an artifact" do
    source = "~1\n"
    revision = unary_tilde_guard_revision(source)
    parsed = AdamasV2::Parser.new(revision).parse

    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    tilde_calls = tree.nodes.select { |node| node.kind.call? && node.name == "~" }
    tilde_calls.size.should eq(1)
    tilde = tilde_calls.first
    tilde.call_form.should eq(AdamasV2::CallForm::Operator)
    tilde.children.size.should eq(1)

    workspace = unary_tilde_guard_workspace
    Dir.mkdir(workspace)
    output = File.join(workspace, "native-output")
    begin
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
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
      rejected_span.validate_for!(revision)
      rejected_span.start_byte.should eq(tilde.span.start_byte)
      rejected_span.end_byte.should eq(tilde.span.end_byte)
      File.exists?(output).should be_false
      Dir.glob(File.join(workspace, ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
      Dir.children(workspace).should be_empty
    ensure
      FileUtils.rm_rf(workspace)
    end
  end
end
