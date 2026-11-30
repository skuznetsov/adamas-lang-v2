require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private POINTER_TYPE_REFUSAL_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private POINTER_TYPE_REFUSAL_TARGET = "aarch64-apple-darwin25.6.0"

private def pointer_type_refusal_output(label : String) : String
  scratch_root = ENV["TMPDIR"]? || "/opt/mldata_ssd/adamas-v2/pointer-types-20261027-consumer-01"
  File.join(
    scratch_root,
    "adamas-v2-pointer-type-refusal-#{Process.pid}-#{label}"
  )
end

private def pointer_type_refusal_check(
  source : String,
  label : String,
  expected_code : AdamasV2::NativeDiagnosticCode = AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
  expected_message : String? = nil,
  expected_source_fragment : String? = nil,
) : Nil
  output = pointer_type_refusal_output(label)
  owns_output = false
  FileUtils.mkdir_p(File.dirname(output))
  File.symlink?(output).should be_false, label
  File.exists?(output).should be_false, label
  owns_output = true

  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "pointer-type-native-refusal-#{label}",
      "mem://pointer-type-native-refusal/#{label}",
      "root"
    ),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  parsed.tree.not_nil!.nodes.count { |node| node.kind.to_s == "PointerType" }.should be > 0

  result = AdamasV2::NativeSliceCompiler.new(POINTER_TYPE_REFUSAL_MANIFEST).compile(
    revision,
    output,
    POINTER_TYPE_REFUSAL_TARGET,
    "debug",
    true
  )
  result.success?.should be_false, label
  result.executable_path.should be_nil, label
  diagnostic = result.diagnostic.not_nil!
  diagnostic.code.should eq(expected_code), label
  if message = expected_message
    diagnostic.message.should eq(message), label
  end
  if fragment = expected_source_fragment
    range = diagnostic.range.as?(AdamasV2::SourceSpan)
    range.should_not be_nil, label
    expected_start = source.index(fragment).not_nil!.to_i64
    range.not_nil!.start_byte.should eq(expected_start), label
    range.not_nil!.end_byte.should eq(expected_start + fragment.bytesize.to_i64), label
  end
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

describe "native refusal for pointer types" do
  it "returns UnsupportedSyntax without output for pointer cast targets" do
    pointer_type_refusal_check("42.as(UInt32*)\n1\n", "pointer-cast-target")
  end

  it "returns a source-ranged type refusal without output for pointer callable signatures" do
    source = <<-CRYSTAL
      def pointer_result(value : Int32*) : Int32
        1
      end

      pointer_result(1)
      CRYSTAL
    pointer_type_refusal_check(
      source,
      "pointer-callable-signature",
      AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
      "composed function types are outside the scalar slice",
      "Int32*"
    )
  end
end
