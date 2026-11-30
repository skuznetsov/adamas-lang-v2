require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private NONEMPTY_ARRAY_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private NONEMPTY_ARRAY_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def nonempty_array_native_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-v2-nonempty-array-native-#{Process.pid}-#{label}"
  )
end

private def nonempty_array_native_expect_unsupported(
  source : String,
  array_source : String,
  label : String,
  lower_array : Bool = false,
) : Nil
  output = nonempty_array_native_output(label)
  owns_output = false
  File.symlink?(output).should be_false, label
  File.exists?(output).should be_false, label
  owns_output = true

  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("nonempty-array-native-#{label}", "mem://nonempty-array-native/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

  tree = parsed.tree.not_nil!
  array_start = source.index(array_source).not_nil!.to_i64
  array_end = array_start + array_source.bytesize
  array_nodes = tree.nodes.select do |node|
    node.span.start_byte == array_start && node.span.end_byte == array_end && node.children.size == 2
  end
  array_nodes.size.should eq(1), label
  array = array_nodes.first
  element_texts = array.children.map do |child_ref|
    element = tree.nodes.find { |node| node.ref == child_ref }.not_nil!
    element.kind.to_s.should eq("NumberLiteral"), label
    element.span.validate_for!(revision)
    String.new(revision.bytes[element.span.start_byte.to_i...element.span.end_byte.to_i])
  end
  element_texts.should eq(["1", "2"]), label

  if lower_array
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [array.ref], array.span)
    lowered.success?.should be_false, label
    lowered.tree.should be_nil, label
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), label
    diagnostic.range.should be_a(AdamasV2::SourceSpan), label
    rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
    rejected_span.validate_for!(revision)
    rejected_span.start_byte.should eq(array.span.start_byte), label
    rejected_span.end_byte.should eq(array.span.end_byte), label
  end

  result = AdamasV2::NativeSliceCompiler.new(NONEMPTY_ARRAY_NATIVE_MANIFEST).compile(
    revision,
    output,
    NONEMPTY_ARRAY_NATIVE_TARGET,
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

describe "nonempty array expression native refusal boundary" do
  it "refuses a top-level array before otherwise supported scalar code" do
    nonempty_array_native_expect_unsupported(
      "[1, 2]\n1\n",
      "[1, 2]",
      "root-array-before-scalar",
      lower_array: true
    )
  end

  it "refuses a composed top-level array receiver without publishing an executable" do
    nonempty_array_native_expect_unsupported("[1, 2].size\n1\n", "[1, 2]", "array-receiver-before-scalar")
  end
end
