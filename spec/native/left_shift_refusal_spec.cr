require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private LEFT_SHIFT_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private LEFT_SHIFT_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class LeftShiftNativeWorkspace
  getter root : String

  @identity : File::Info?
  @owned : Bool

  def initialize
    @root = ""
    @identity = nil
    @owned = false
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-left-shift-native-#{Random::Secure.rand(UInt64).to_s(16)}")
      begin
        Dir.mkdir(candidate, 0o700)
      rescue File::AlreadyExistsError
        next
      end
      @root = candidate
      @identity = File.info(candidate, false)
      @owned = true
      break
    end
    raise "could not reserve a private left-shift workspace" unless @owned
    verify_identity!
  end

  def absolute(name : String) : String
    File.expand_path(name, @root)
  end

  def remove : Nil
    return unless @owned
    current = File.info?(@root, false)
    return unless current && current.directory? && !current.symlink?
    return unless identity = @identity
    return unless identity.same_file?(current)
    FileUtils.rm_rf(@root)
    @owned = false
    @identity = nil
  end

  private def verify_identity! : Nil
    info = File.info(@root, false)
    raise "left-shift workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "left-shift workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "left-shift workspace identity changed" unless identity = @identity
    raise "left-shift workspace identity changed" unless identity.same_file?(info)
  end
end

private def left_shift_native_revision(source : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("left-shift-native-refusal", "mem://left-shift-native/refusal", "root"),
    source.to_slice
  )
end

private def left_shift_native_no_artifacts(workspace : LeftShiftNativeWorkspace, output : String) : Nil
  File.exists?(output).should be_false
  File.symlink?(output).should be_false
  Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
end

describe AdamasV2::NativeSliceCompiler do
  it "refuses a parsed left-shift Call before publishing native artifacts" do
    workspace = LeftShiftNativeWorkspace.new
    begin
      output = workspace.absolute("left-shift-output")
      source = <<-CRYSTAL
        class LeftShiftNativeRefusal
          def self.answer : Int32
            8 << 1
          end
        end
        LeftShiftNativeRefusal.answer()
        CRYSTAL
      revision = left_shift_native_revision(source)
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

      tree = parsed.tree.not_nil!
      call = tree.nodes.find { |node| node.kind.call? && node.name == "<<" }.not_nil!
      call.call_form.should eq(AdamasV2::CallForm::Operator)
      call.children.size.should eq(2)
      call.name_span.should_not be_nil
      source_text = String.new(revision.bytes[call.span.start_byte.to_i...call.span.end_byte.to_i])
      source_text.should eq("8 << 1")

      result = AdamasV2::NativeSliceCompiler.new(LEFT_SHIFT_NATIVE_MANIFEST).compile(
        revision,
        output,
        LEFT_SHIFT_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_false
      result.executable_path.should be_nil
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("call form is outside the scalar slice")
      range = diagnostic.range.as(AdamasV2::SourceSpan)
      range.validate_for!(revision)
      range.start_byte.should eq(call.span.start_byte)
      range.end_byte.should eq(call.span.end_byte)
      String.new(revision.bytes[range.start_byte.to_i...range.end_byte.to_i]).should eq(source_text)
      left_shift_native_no_artifacts(workspace, output)
    ensure
      workspace.remove
    end
  end
end
