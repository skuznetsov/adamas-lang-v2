require "../spec_helper"
require "file_utils"
require "../support/toolchain_manifest"

private COMMON_CALL_BLOCK_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private COMMON_CALL_BLOCK_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def common_call_block_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-call-block-native-refusal", "mem://common-call-block-native-refusal/#{label}", "root"),
    source.to_slice
  )
end

private class CommonCallBlockNativeResolverSpy < AdamasV2::ScalarCallResolver
  getter calls : Array(Tuple(String, Int32, AdamasV2::SourceSpan))

  def initialize
    @calls = [] of Tuple(String, Int32, AdamasV2::SourceSpan)
  end

  def resolve(name : String, argument_count : Int32, span : AdamasV2::SourceSpan) : AdamasV2::ScalarResolvedCall
    @calls << {name, argument_count, span}
    raise AdamasV2::ScalarCallResolutionError.new(AdamasV2::NativeDiagnostic.new(
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall,
      "resolver must not observe payload below a whole-call block refusal",
      span
    ))
  end
end

private def common_call_block_native_output(label : String) : String
  File.join(
    ENV["TMPDIR"]? || "/private/tmp",
    "adamas-v2-common-call-block-native-#{Process.pid}-#{label}"
  )
end

describe AdamasV2::ScalarLowerer do
  it "classifies BlockArgument separately and refuses its whole call before resolving payloads" do
    source = "consume(payload(), &missing())\n"
    revision = common_call_block_native_revision(source, "block-argument-whole-call")
    parsed = AdamasV2::Parser.new(revision).parse
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
    tree = parsed.tree.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    call.children.size.should eq(2)
    tree.resolve(call.children.first).name.should eq("payload")
    block_argument = tree.resolve(call.children.last)
    block_argument.kind.to_s.should eq("BlockArgument")
    block_argument.children.size.should eq(1)
    tree.resolve(block_argument.children.first).name.should eq("missing")

    effects = AdamasV2::ProjectNativeMacroSourceEffects.capture_revision(revision, tree)
    context = effects.context_for(call)
    context.should_not be_nil
    context = context.not_nil!
    context.positional_count.should eq(1)
    context.has_block.should be_true

    resolver = CommonCallBlockNativeResolverSpy.new
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [call.ref],
      call.span,
      call_resolver: resolver
    )
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    range = diagnostic.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(call.span.start_byte)
    range.end_byte.should eq(call.span.end_byte)
    resolver.calls.should be_empty
  end

  it "keeps a BlockArgument call out of native artifacts" do
    source = "consume(payload(), &missing())\n"
    output = common_call_block_native_output("block-argument")
    owns_output = false
    File.symlink?(output).should be_false
    File.exists?(output).should be_false
    owns_output = true

    revision = common_call_block_native_revision(source, "block-argument-artifact-guard")
    parsed = AdamasV2::Parser.new(revision).parse
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
    tree = parsed.tree.not_nil!
    call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    result = AdamasV2::NativeSliceCompiler.new(COMMON_CALL_BLOCK_NATIVE_MANIFEST).compile(
      revision,
      output,
      COMMON_CALL_BLOCK_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    range = diagnostic.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(call.span.start_byte)
    range.end_byte.should eq(call.span.end_byte)
    File.exists?(output).should be_false
    Dir.glob(
      File.join(
        File.dirname(output),
        ".#{File.basename(output)}.adamas-native-#{Process.pid}-*"
      )
    ).should be_empty
  ensure
    FileUtils.rm_rf(output) if owns_output && output
  end

  it "refuses the selected CallWithBlock before resolving its nested payload or producing a lowered tree" do
    source = <<-CRYSTAL
      class CommonCallBlockNativeRefusal
        def run(value : Int32) : Int32
          values.each do |item|
            missing(value)
          end
        end
      end
      CRYSTAL
    revision = common_call_block_native_revision(source, "whole-wrapper-before-payload")
    parsed = AdamasV2::Parser.new(revision).parse
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
    tree = parsed.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.call_with_block?).not_nil!
    wrapper.children.size.should eq(2)
    tree.resolve(wrapper.children.first).name.should eq("each")
    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.children.size.should eq(1)
    nested_call = tree.resolve(block.children.first)
    nested_call.kind.call?.should be_true
    nested_call.name.should eq("missing")

    resolver = CommonCallBlockNativeResolverSpy.new
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [wrapper.ref],
      wrapper.span,
      call_resolver: resolver
    )

    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    span = diagnostic.range.as(AdamasV2::SourceSpan)
    span.start_byte.should eq(wrapper.span.start_byte)
    span.end_byte.should eq(wrapper.span.end_byte)
    resolver.calls.should be_empty
  end

  it "keeps a newly admitted root CallWithBlock out of native artifacts" do
    source = "values.each { |item| missing(item) }\n"
    output = common_call_block_native_output("root-brace-block")
    owns_output = false
    File.symlink?(output).should be_false
    File.exists?(output).should be_false
    owns_output = true

    revision = common_call_block_native_revision(source, "root-brace-block")
    parsed = AdamasV2::Parser.new(revision).parse
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
    tree = parsed.tree.not_nil!
    wrapper = tree.resolve(tree.root)
    wrapper.kind.call_with_block?.should be_true
    wrapper.children.size.should eq(2)
    tree.resolve(wrapper.children.first).name.should eq("each")
    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.children.size.should eq(1)
    tree.resolve(block.children.first).name.should eq("missing")

    result = AdamasV2::NativeSliceCompiler.new(COMMON_CALL_BLOCK_NATIVE_MANIFEST).compile(
      revision,
      output,
      COMMON_CALL_BLOCK_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(
      File.join(
        File.dirname(output),
        ".#{File.basename(output)}.adamas-native-#{Process.pid}-*"
      )
    ).should be_empty
  ensure
    FileUtils.rm_rf(output) if owns_output && output
  end

  it "refuses a postfix receiver-brace control before producing native artifacts" do
    source = "fallback() if values.any? { |value| value > 0 }\n"
    output = common_call_block_native_output("postfix-condition-brace")
    owns_output = false
    File.symlink?(output).should be_false
    File.exists?(output).should be_false
    owns_output = true

    revision = common_call_block_native_revision(source, "postfix-condition-brace")
    parsed = AdamasV2::Parser.new(revision).parse
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
    tree = parsed.tree.not_nil!
    control = tree.resolve(tree.root)
    control.kind.if?.should be_true
    tree.receiver_brace_postfix_control_member?(control.ref).should be_true
    condition = tree.resolve(control.children.first)
    condition.kind.call_with_block?.should be_true
    tree.receiver_brace_postfix_control_member?(condition.ref).should be_true
    tree.resolve(condition.children.first).name.should eq("any?")

    result = AdamasV2::NativeSliceCompiler.new(COMMON_CALL_BLOCK_NATIVE_MANIFEST).compile(
      revision,
      output,
      COMMON_CALL_BLOCK_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("postfix receiver brace conditions are outside the native scalar slice")
    range = diagnostic.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(control.span.start_byte)
    range.end_byte.should eq(control.span.end_byte)
    File.exists?(output).should be_false
    Dir.glob(
      File.join(
        File.dirname(output),
        ".#{File.basename(output)}.adamas-native-#{Process.pid}-*"
      )
    ).should be_empty
  ensure
    FileUtils.rm_rf(output) if owns_output && output
  end
end
