require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private GROUPED_RECEIVER_SHORTHAND_GUARD_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private GROUPED_RECEIVER_SHORTHAND_GUARD_TARGET = "aarch64-apple-darwin25.6.0"

private def grouped_receiver_shorthand_guard_revision(source : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "grouped-receiver-shorthand-native-guard",
      "mem://grouped-receiver-shorthand-native-guard/full-target",
      "root"
    ),
    source.to_slice
  )
end

private def grouped_receiver_shorthand_guard_output(label : String) : String
  File.join(ENV["TMPDIR"], "grouped-receiver-shorthand-native-guard-#{Process.pid}-#{label}")
end

describe "grouped receiver shorthand native boundary" do
  it "rejects the complete target after parsing without publishing or replacing output" do
    output = nil.as(String?)
    existing_output = nil.as(String?)
    owns_output = false
    owns_existing_output = false
    source = "class GroupedReceiverShorthandGuard\n  def probe\n    @count = (@previous.try(&.count) || 0) + 1\n  end\nend\n"
    revision = grouped_receiver_shorthand_guard_revision(source)
    parse = AdamasV2::Parser.new(revision).parse
    parse.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parse.tree.not_nil!
    tree.nodes.count(&.kind.shorthand_block?).should eq(1)

    output = grouped_receiver_shorthand_guard_output("fresh")
    File.exists?(output).should be_false
    owns_output = true
    fresh_staging = File.join(
      File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*"
    )
    Dir.glob(fresh_staging).should be_empty

    compiler = AdamasV2::NativeSliceCompiler.new(GROUPED_RECEIVER_SHORTHAND_GUARD_MANIFEST)
    fresh = compiler.compile(revision, output, GROUPED_RECEIVER_SHORTHAND_GUARD_TARGET, "debug", true)
    fresh.success?.should be_false
    fresh.executable_path.should be_nil
    fresh.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(fresh_staging).should be_empty

    existing_output = grouped_receiver_shorthand_guard_output("existing")
    File.exists?(existing_output).should be_false
    owns_existing_output = true
    FileUtils.mkdir_p(existing_output)
    marker = File.join(existing_output, "preserve.bin")
    File.write(marker, "keep existing bytes\n")
    existing_staging = File.join(
      File.dirname(existing_output), ".#{File.basename(existing_output)}.adamas-native-#{Process.pid}-*"
    )
    Dir.glob(existing_staging).should be_empty

    existing = compiler.compile(revision, existing_output, GROUPED_RECEIVER_SHORTHAND_GUARD_TARGET, "debug", true)
    existing.success?.should be_false
    existing.executable_path.should be_nil
    existing.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::OutputExists)
    File.read(marker).should eq("keep existing bytes\n")
    Dir.glob(existing_staging).should be_empty
  ensure
    FileUtils.rm_rf(output) if output && owns_output
    FileUtils.rm_rf(existing_output) if existing_output && owns_existing_output
  end
end
