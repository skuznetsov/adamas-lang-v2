require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private RECEIVER_BRACE_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private RECEIVER_BRACE_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def receiver_brace_native_revision(source : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-brace-native-refusal", "mem://receiver-brace-native-refusal", "root"),
    source.to_slice
  )
end

describe "postfix receiver brace native boundary" do
  it "refuses If and Unless controls and each sealed condition member as selected roots" do
    [
      {"if", AdamasV2::SyntaxNodeKind::If},
      {"unless", AdamasV2::SyntaxNodeKind::Unless},
    ].each do |keyword, expected_kind|
      source = <<-CRYSTAL
        class ReceiverBraceNativeRefusal
          def answer(items : String) : Int32
            fallback() #{keyword} items.ready? { |token| consume(token) }
          end
        end
        CRYSTAL
      revision = receiver_brace_native_revision(source)
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      control = tree.nodes.find do |node|
        node.kind == expected_kind && tree.receiver_brace_postfix_control_member?(node.ref)
      end.not_nil!
      condition = tree.resolve(control.children.first)
      block = tree.resolve(condition.children.last)

      [control, condition, block].each do |selected|
        lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [selected.ref], selected.span)
        lowered.success?.should be_false
        lowered.tree.should be_nil
        diagnostic = lowered.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
        diagnostic.message.should eq("postfix receiver brace conditions are outside the native scalar slice")
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.start_byte.should eq(selected.span.start_byte)
        span.end_byte.should eq(selected.span.end_byte)
      end
    end
  end

  it "refuses native compilation before publishing output artifacts" do
    source = <<-CRYSTAL
      class ReceiverBraceNativeArtifactRefusal
        def self.answer : Int32
          items = 1
          7 unless items.ready? { |token| consume(token) }
        end
      end
      ReceiverBraceNativeArtifactRefusal.answer()
      CRYSTAL
    output = File.join(ENV["TMPDIR"]? || "/private/tmp", "receiver-brace-native-#{Process.pid}-refusal")
    File.exists?(output).should be_false
    revision = receiver_brace_native_revision(source)
    result = AdamasV2::NativeSliceCompiler.new(RECEIVER_BRACE_NATIVE_MANIFEST).compile(
      revision,
      output,
      RECEIVER_BRACE_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    result.executable_path.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.message.should eq("postfix receiver brace conditions are outside the native scalar slice")
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-*")).should be_empty
  end
end
