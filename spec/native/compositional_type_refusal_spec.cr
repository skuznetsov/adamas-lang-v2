require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private COMPOSITIONAL_TYPE_REFUSAL_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private COMPOSITIONAL_TYPE_REFUSAL_TARGET = "aarch64-apple-darwin25.6.0"

private def compositional_type_refusal_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-v2-compositional-type-refusal-#{Process.pid}-#{label}"
  )
end

private def compositional_type_refusal_check(source : String, label : String) : Nil
  output = compositional_type_refusal_output(label)
  owns_output = false
  File.exists?(output).should be_false, label
  owns_output = true

  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "compositional-type-native-refusal",
      "mem://compositional-type-native-refusal/#{label}",
      "root"
    ),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

  result = AdamasV2::NativeSliceCompiler.new(COMPOSITIONAL_TYPE_REFUSAL_MANIFEST).compile(
    revision,
    output,
    COMPOSITIONAL_TYPE_REFUSAL_TARGET,
    "debug",
    true
  )
  result.success?.should be_false, label
  result.executable_path.should be_nil, label
  diagnostic = result.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax),
    "#{label}: #{diagnostic.code}: #{diagnostic.message}"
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

describe "native refusal for recursive free-function type nodes" do
  it "returns UnsupportedSyntax without creating output for Generic, Union, and Grouped parameter/result types" do
    cases = [
      {
        "generic-parameter",
        "def generic_parameter(value : Array(Int32)) : Int32\n  1\nend\ngeneric_parameter(1)\n",
      },
      {
        "union-parameter",
        "def union_parameter(value : Int32 | String) : Int32\n  1\nend\nunion_parameter(1)\n",
      },
      {
        "grouped-parameter",
        "def grouped_parameter(value : (Int32 | String)) : Int32\n  1\nend\ngrouped_parameter(1)\n",
      },
      {
        "generic-result",
        "def generic_result() : Array(Int32)\n  1\nend\ngeneric_result()\n",
      },
      {
        "union-result",
        "def union_result() : Int32 | String\n  1\nend\nunion_result()\n",
      },
      {
        "grouped-result",
        "def grouped_result() : (Int32 | String)\n  1\nend\ngrouped_result()\n",
      },
      {
        "fixed-array-parameter",
        "def fixed_array_parameter(value : UInt8[128]) : Int32\n  1\nend\nfixed_array_parameter(1)\n",
      },
      {
        "fixed-array-result",
        "def fixed_array_result() : UInt8[128]\n  1\nend\nfixed_array_result()\n",
      },
    ]

    cases.each do |label, source|
      compositional_type_refusal_check(source, label)
    end
  end
end
