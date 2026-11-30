require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private ORDINARY_CAST_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private ORDINARY_CAST_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def ordinary_cast_native_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-v2-ordinary-cast-native-#{Process.pid}-#{label}"
  )
end

private def ordinary_cast_native_expect_unsupported(source : String, label : String) : Nil
  output = ordinary_cast_native_output(label)
  owns_output = false
  File.symlink?(output).should be_false, label
  File.exists?(output).should be_false, label
  owns_output = true

  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("ordinary-cast-native-#{label}", "mem://ordinary-cast-native/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  parsed.tree.not_nil!.nodes.count { |node| node.kind.to_s == "Cast" }.should eq(1)

  result = AdamasV2::NativeSliceCompiler.new(ORDINARY_CAST_NATIVE_MANIFEST).compile(
    revision,
    output,
    ORDINARY_CAST_NATIVE_TARGET,
    "debug",
    true
  )
  result.success?.should be_false, label
  result.executable_path.should be_nil, label
  result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), label
  File.exists?(output).should be_false, label
  Dir.glob(
    File.join(
      File.dirname(output),
      ".#{File.basename(output)}.adamas-native-#{Process.pid}-*"
    )
  ).should be_empty, label
ensure
  FileUtils.rm_rf(output) if owns_output && output
end

describe "ordinary Cast native refusal boundary" do
  it "does not silently skip a root Cast before supported scalar code" do
    ordinary_cast_native_expect_unsupported("42.as(Int32)\n1\n", "root-cast-before-scalar")
  end

  it "does not silently skip a method Cast before supported root call and scalar code" do
    source = <<-CRYSTAL
      class OrdinaryCastNativeGuard
        def self.answer(value : Int32) : Int32
          value.as(Int32)
        end
      end

      OrdinaryCastNativeGuard.answer(7)
      1
      CRYSTAL
    ordinary_cast_native_expect_unsupported(source, "method-cast-before-root-call")
  end
end
