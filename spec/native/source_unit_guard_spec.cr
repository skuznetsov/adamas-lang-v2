require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private SOURCE_UNIT_GUARD_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private SOURCE_UNIT_GUARD_TARGET   = "aarch64-apple-darwin25.6.0"

private def source_unit_guard_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("source-unit-guard", "mem://source-unit-guard/#{label}", "root"),
    source.to_slice
  )
end

private def source_unit_guard_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-source-unit-guard-#{Process.pid}-#{label}"
  )
end

private def source_unit_guard_diagnostic(source : String, label : String) : Nil
  output = source_unit_guard_output(label)
  FileUtils.rm_rf(output)
  revision = source_unit_guard_revision(source, label)
  parse = AdamasV2::Parser.new(revision).parse
  parse.status.should eq(AdamasV2::ParseStatus::Complete)

  result = AdamasV2::NativeSliceCompiler.new(SOURCE_UNIT_GUARD_MANIFEST).compile(
    revision, output, SOURCE_UNIT_GUARD_TARGET, "debug", true
  )
  result.success?.should be_false
  result.executable_path.should be_nil
  result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  File.exists?(output).should be_false
  Dir.glob(
    File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")
  ).should be_empty
ensure
  FileUtils.rm_rf(output) if output
end

private def source_unit_guard_harness(source : String, label : String, expected : String) : Nil
  output = source_unit_guard_output(label)
  FileUtils.rm_rf(output)
  revision = source_unit_guard_revision(source, label)
  result = AdamasV2::NativeSliceCompiler.new(SOURCE_UNIT_GUARD_MANIFEST).compile(
    revision, output, SOURCE_UNIT_GUARD_TARGET, "debug", true
  )
  unless result.success?
    raise "native source-unit guard compile failed for #{label}: #{result.diagnostic.try(&.message)}"
  end

  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq(expected)
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(output) if output
end

describe AdamasV2::NativeSliceCompiler do
  it "rejects a reached plain string literal without publishing artifacts" do
    source_unit_guard_diagnostic("\"native strings are outside this slice\"", "reached-string")
  end

  it "rejects top-level require without resolving or loading the named file" do
    missing_path = "adamas_v2_native_guard_missing_#{Process.pid}"
    File.exists?(missing_path).should be_false
    source_unit_guard_diagnostic("require \"#{missing_path}\"\n7", "top-level-require")
    File.exists?(missing_path).should be_false
  end

  it "leaves an uncalled function body containing a string literal lazy" do
    source = "def bad() : Int32\n  \"not an Int32\"\nend\n7"
    source_unit_guard_harness(source, "unused-string-function", "VALUE 7\n")
  end

  it "statically checks a string literal function body reached from a false branch" do
    source = "if false\n  bad()\nelse\n  7\nend\ndef bad() : Int32\n  \"not an Int32\"\nend"
    source_unit_guard_diagnostic(source, "dead-call-string-function")
  end
end
