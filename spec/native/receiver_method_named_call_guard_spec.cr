require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private RECEIVER_METHOD_NAMED_CALL_GUARD_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private RECEIVER_METHOD_NAMED_CALL_GUARD_TARGET = "aarch64-apple-darwin25.6.0"

private def receiver_method_named_call_guard_revision : AdamasV2::SourceRevision
  source = <<-CR
    class ReceiverMethodNamedCallNativeGuard
      def self.make(value : Int32) : Int32
        build(value: value)
      end
    end
    CR
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "receiver-method-named-call-native-guard",
      "mem://receiver-method-named-call-native-guard/direct-self",
      "root"
    ),
    source.to_slice
  )
end

private def receiver_method_named_call_guard_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-v2-receiver-method-named-call-guard-#{Process.pid}-#{label}"
  )
end

describe "direct-self named call native guard" do
  it "parses the named call but refuses native publication and preserves existing output" do
    fresh_output = nil.as(String?)
    existing_output = nil.as(String?)
    owns_fresh_output = false
    owns_existing_output = false

    revision = receiver_method_named_call_guard_revision
    parse = AdamasV2::Parser.new(revision).parse
    parse.status.should eq(AdamasV2::ParseStatus::Complete), parse.issue.try(&.message)

    tree = parse.tree.not_nil!
    tree.nodes.count { |node| node.kind.to_s == "MethodSelfReceiver" && node.value == "self" }.should eq(1)
    build = tree.nodes.find do |node|
      node.kind.call? && node.name == "build" &&
        node.call_form == AdamasV2::CallForm::ParenthesizedDirect
    end.not_nil!
    named = tree.nodes.find do |node|
      node.kind.to_s == "NamedArgument" && node.name == "value"
    end.not_nil!
    build.children.should contain(named.ref)
    tree.named_call_argument_member?(named.ref).should be_true

    fresh_output = receiver_method_named_call_guard_output("fresh")
    File.exists?(fresh_output).should be_false
    owns_fresh_output = true
    fresh_staging = File.join(
      File.dirname(fresh_output), ".#{File.basename(fresh_output)}.adamas-native-#{Process.pid}-*"
    )
    Dir.glob(fresh_staging).should be_empty

    compiler = AdamasV2::NativeSliceCompiler.new(RECEIVER_METHOD_NAMED_CALL_GUARD_MANIFEST)
    fresh = compiler.compile(
      revision, fresh_output, RECEIVER_METHOD_NAMED_CALL_GUARD_TARGET, "debug", true
    )
    fresh.success?.should be_false
    fresh.executable_path.should be_nil
    diagnostic = fresh.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("named call arguments are outside the native scalar lowering slice")
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    diagnostic_span = diagnostic.range.as(AdamasV2::SourceSpan)
    diagnostic_span.validate_for!(revision)
    diagnostic_span.start_byte.should eq(build.span.start_byte)
    diagnostic_span.end_byte.should eq(build.span.end_byte)
    build.span.validate_for!(revision)
    String.new(revision.bytes[diagnostic_span.start_byte.to_i...diagnostic_span.end_byte.to_i]).should eq("build(value: value)")
    File.exists?(fresh_output).should be_false
    Dir.glob(fresh_staging).should be_empty

    existing_output = receiver_method_named_call_guard_output("existing")
    File.exists?(existing_output).should be_false
    owns_existing_output = true
    FileUtils.mkdir_p(existing_output)
    marker = File.join(existing_output, "preserve.bin")
    File.write(marker, "keep existing bytes\n")
    existing_staging = File.join(
      File.dirname(existing_output), ".#{File.basename(existing_output)}.adamas-native-#{Process.pid}-*"
    )
    Dir.glob(existing_staging).should be_empty

    existing = compiler.compile(
      revision, existing_output, RECEIVER_METHOD_NAMED_CALL_GUARD_TARGET, "debug", true
    )
    existing.success?.should be_false
    existing.executable_path.should be_nil
    existing.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::OutputExists)
    File.read(marker).should eq("keep existing bytes\n")
    Dir.glob(existing_staging).should be_empty
  ensure
    FileUtils.rm_rf(fresh_output) if fresh_output && owns_fresh_output
    FileUtils.rm_rf(existing_output) if existing_output && owns_existing_output
  end
end
