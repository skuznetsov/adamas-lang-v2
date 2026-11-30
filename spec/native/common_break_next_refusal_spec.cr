require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private COMMON_BREAK_NEXT_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private COMMON_BREAK_NEXT_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def common_break_next_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-break-next-native", "mem://common-break-next-native/#{label}", "root"),
    source.to_slice
  )
end

private def common_break_next_native_output_directory(label : String) : String
  temporary = ENV["TMPDIR"]? || "/private/tmp"
  File.join(temporary, "common-break-next-native-#{Process.pid}-#{label}")
end

private def common_break_next_assert_native_refusal(source : String, kind : AdamasV2::SyntaxNodeKind, keyword : String, label : String) : Nil
  output_directory = common_break_next_native_output_directory(label)
  output_directory_owned = false
  Dir.mkdir(output_directory)
  output_directory_owned = true
  output = File.join(output_directory, "output")
  File.exists?(output).should be_false

  revision = common_break_next_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  transfer = parsed.tree.not_nil!.nodes.find { |node| node.kind == kind }.not_nil!
  transfer_text = String.new(revision.bytes[transfer.span.start_byte.to_i32...transfer.span.end_byte.to_i32])
  transfer_text.starts_with?(keyword).should be_true
  transfer.children.size.should eq(1)
  payload = parsed.tree.not_nil!.resolve(transfer.children.first)
  payload_text = String.new(revision.bytes[payload.span.start_byte.to_i32...payload.span.end_byte.to_i32])
  payload_text.should contain("_i64")

  result = AdamasV2::NativeSliceCompiler.new(COMMON_BREAK_NEXT_NATIVE_MANIFEST).compile(
    revision,
    output,
    COMMON_BREAK_NEXT_NATIVE_TARGET,
    "debug",
    true
  )
  result.success?.should be_false
  diagnostic = result.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  diagnostic.message.should eq("#{keyword.capitalize} control transfer is outside the scalar lowering slice")
  diagnostic.range.should be_a(AdamasV2::SourceSpan)
  range = diagnostic.range.as(AdamasV2::SourceSpan)
  range.validate_for!(revision)
  range.start_byte.should eq(transfer.span.start_byte)
  range.end_byte.should eq(transfer.span.end_byte)
  String.new(revision.bytes[range.start_byte.to_i32...range.end_byte.to_i32]).should eq(transfer_text)
  File.exists?(output).should be_false
  Dir.glob(File.join(output_directory, ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
ensure
  if directory = output_directory
    FileUtils.rm_rf(directory) if output_directory_owned && File.exists?(directory)
  end
end

describe "common Break/Next native refusal" do
  it "refuses a root Break at its whole source span before lowering the Int64 payload" do
    source = "break 99_i64\n"
    common_break_next_assert_native_refusal(source, AdamasV2::SyntaxNodeKind::Break, "break", "root-break")
  end

  it "refuses a root Next at its whole source span before lowering the Int64 payload" do
    source = "next 7_i64\n"
    common_break_next_assert_native_refusal(source, AdamasV2::SyntaxNodeKind::Next, "next", "root-next")
  end
end
