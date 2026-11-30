require "spec"
require "file_utils"
require "../spec_helper"
require "../support/toolchain_manifest"

private RECEIVER_COMMAND_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private RECEIVER_COMMAND_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class ReceiverCommandNativeResolverSpy < AdamasV2::ScalarCallResolver
  getter calls : Array(String)

  def initialize
    @calls = [] of String
  end

  def resolve(name : String, argument_count : Int32, span : AdamasV2::SourceSpan) : AdamasV2::ScalarResolvedCall
    @calls << name
    raise AdamasV2::ScalarCallResolutionError.new(AdamasV2::NativeDiagnostic.new(
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall,
      "receiver-command payload must remain below whole-wrapper refusal",
      span
    ))
  end
end

private def receiver_command_native_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-v2-receiver-command-#{Process.pid}-#{label}"
  )
end

describe "receiver command native guard" do
  it "refuses a plain receiver command before resolving its receiver or arguments" do
    source = "receiver.wait argument\n"
    output = receiver_command_native_output("plain-call")
    owns_output = false
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("receiver-command-native", "mem://receiver-command-native/plain-call", "root"),
      source.to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
    tree = parsed.tree.not_nil!
    call = tree.resolve(tree.root)
    call.kind.call?.should be_true
    call.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    call.name.should eq("wait")
    call.children.size.should eq(2)
    String.new(revision.bytes[call.span.start_byte.to_i...call.span.end_byte.to_i]).should eq("receiver.wait argument")

    resolver = ReceiverCommandNativeResolverSpy.new
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [call.ref],
      call.span,
      call_resolver: resolver
    )
    lowered.success?.should be_false
    lowered.tree.should be_nil
    lowered.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    range = lowered.diagnostic.not_nil!.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(call.span.start_byte)
    range.end_byte.should eq(call.span.end_byte)
    lowered.diagnostic.not_nil!.message.should eq("call form is outside the scalar slice")
    resolver.calls.should be_empty

    File.symlink?(output).should be_false
    File.exists?(output).should be_false
    owns_output = true
    result = AdamasV2::NativeSliceCompiler.new(RECEIVER_COMMAND_NATIVE_MANIFEST).compile(
      revision,
      output,
      RECEIVER_COMMAND_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    native_range = diagnostic.range.as(AdamasV2::SourceSpan)
    native_range.start_byte.should eq(call.span.start_byte)
    native_range.end_byte.should eq(call.span.end_byte)
    diagnostic.message.should eq("call form is outside the scalar slice")
    File.exists?(output).should be_false
    Dir.glob(
      File.join(
        File.dirname(output),
        ".#{File.basename(output)}.adamas-native-#{Process.pid}-*"
      )
    ).should be_empty
  ensure
    FileUtils.rm_f(output) if owns_output && output
  end

  it "refuses the whole attached receiver command before lowering payloads or writing an artifact" do
    source = "receiver.wait argument do |item|\n  missing(item)\nend\n"
    output = receiver_command_native_output("whole-wrapper")
    owns_output = false
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("receiver-command-native", "mem://receiver-command-native/direct-do", "root"),
      source.to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
    tree = parsed.tree.not_nil!
    wrapper = tree.resolve(tree.root)
    wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    wrapper.children.size.should eq(2)
    call = tree.resolve(wrapper.children.first)
    call.call_form.try(&.to_s).should eq("ReceiverCommandArguments")
    block = tree.resolve(wrapper.children.last)
    block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    tree.resolve(block.children.first).name.should eq("missing")

    resolver = ReceiverCommandNativeResolverSpy.new
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [wrapper.ref],
      wrapper.span,
      call_resolver: resolver
    )
    lowered.success?.should be_false
    lowered.tree.should be_nil
    lowered.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    range = lowered.diagnostic.not_nil!.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(wrapper.span.start_byte)
    range.end_byte.should eq(wrapper.span.end_byte)
    resolver.calls.should be_empty

    File.symlink?(output).should be_false
    File.exists?(output).should be_false
    owns_output = true
    result = AdamasV2::NativeSliceCompiler.new(RECEIVER_COMMAND_NATIVE_MANIFEST).compile(
      revision,
      output,
      RECEIVER_COMMAND_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    native_range = diagnostic.range.as(AdamasV2::SourceSpan)
    native_range.start_byte.should eq(wrapper.span.start_byte)
    native_range.end_byte.should eq(wrapper.span.end_byte)
    File.exists?(output).should be_false
    Dir.glob(
      File.join(
        File.dirname(output),
        ".#{File.basename(output)}.adamas-native-#{Process.pid}-*"
      )
    ).should be_empty
  ensure
    FileUtils.rm_f(output) if owns_output && output
  end
end
