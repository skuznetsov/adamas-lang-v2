require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private BREAK_NEXT_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private BREAK_NEXT_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def break_next_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("break-next-native", "mem://break-next-native/#{label}", "root"),
    source.to_slice
  )
end

private def break_next_native_output(label : String) : String
  temporary = ENV["TMPDIR"]? || "/private/tmp"
  File.join(temporary, "break-next-native-#{Process.pid}-#{label}")
end

private def break_next_assert_native_refusal(source : String, keyword : String, label : String) : Nil
  output = break_next_native_output(label)
  File.exists?(output).should be_false

  revision = break_next_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  transfer = parsed.tree.not_nil!.nodes.find do |node|
    node.kind.in?(AdamasV2::SyntaxNodeKind::Break, AdamasV2::SyntaxNodeKind::Next) &&
      String.new(revision.bytes[node.span.start_byte.to_i32...node.span.end_byte.to_i32]).starts_with?(keyword)
  end.not_nil!
  transfer_text = String.new(revision.bytes[transfer.span.start_byte.to_i32...transfer.span.end_byte.to_i32])
  transfer_text.should contain("_i64")

  result = AdamasV2::NativeSliceCompiler.new(BREAK_NEXT_NATIVE_MANIFEST).compile(
    revision,
    output,
    BREAK_NEXT_NATIVE_TARGET,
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
  Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
ensure
  FileUtils.rm_rf(output) if output && File.exists?(output)
end

describe "method-level Break/Next native refusal" do
  it "refuses a valued Break before lowering its Int64 syntax through an owner-static While" do
    source = <<-CRYSTAL
      class BreakNextNativeBreakOwner
        def self.answer : Int32
          while true
            if true
              break 99_i64
            end
          end
          1
        end
      end
      BreakNextNativeBreakOwner.answer()
      CRYSTAL

    break_next_assert_native_refusal(source, "break", "valued-break")
  end

  it "refuses a valued Next before lowering its Int64 syntax through nested owner-static loops" do
    source = <<-CRYSTAL
      class BreakNextNativeNextOwner
        def self.answer : Int32
          outer = 0
          inner = 0
          while outer < 1
            inner = 0
            while inner < 1
              next 7_i64
            end
            outer = outer + 1
          end
          1
        end
      end
      BreakNextNativeNextOwner.answer()
      CRYSTAL

    break_next_assert_native_refusal(source, "next", "valued-next")
  end
end
