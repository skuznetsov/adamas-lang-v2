require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private FLOOR_DIVISION_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private FLOOR_DIVISION_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class FloorDivisionNativeWorkspace
  getter root : String

  @identity : File::Info?
  @owned : Bool

  def initialize
    @root = ""
    @identity = nil
    @owned = false
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-floor-division-native-#{Random::Secure.rand(UInt64).to_s(16)}")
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
    raise "could not reserve a private floor-division workspace" unless @owned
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
    raise "floor-division workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "floor-division workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "floor-division workspace identity changed" unless identity = @identity
    raise "floor-division workspace identity changed" unless identity.same_file?(info)
  end
end

private def floor_division_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("floor-division-native-#{label}", "mem://floor-division-native/#{label}", "root"),
    source.to_slice
  )
end

private def floor_division_native_no_artifacts(workspace : FloorDivisionNativeWorkspace, output : String) : Nil
  File.exists?(output).should be_false
  File.symlink?(output).should be_false
  Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
end

describe AdamasV2::NativeSliceCompiler do
  it "refuses native lowering for parsed division operators outside the scalar slice at exact spans" do
    workspace = FloorDivisionNativeWorkspace.new
    begin
      { {"//", "2_i64"}, {"//", "2_u64"}, {"/", "2"}, {"%", "3"} }.each_with_index do |(operator, literal), index|
        output = workspace.absolute("floor-division-output-#{index}")
        source = <<-CRYSTAL
          class FloorDivisionNativeProbe
            def self.answer : Int32
              8 #{operator} #{literal}
            end
          end
          FloorDivisionNativeProbe.answer()
          CRYSTAL
        revision = floor_division_native_revision(source, "refusal-#{index}")
        parsed = AdamasV2::Parser.new(revision).parse
        parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

        tree = parsed.tree.not_nil!
        call = tree.nodes.find { |node| node.kind.call? && node.name == operator }.not_nil!
        call.call_form.should eq(AdamasV2::CallForm::Operator)
        call.children.size.should eq(2)
        name_span = call.name_span.not_nil!
        String.new(revision.bytes[name_span.start_byte.to_i...name_span.end_byte.to_i]).should eq(operator)
        text = String.new(revision.bytes[call.span.start_byte.to_i...call.span.end_byte.to_i])
        text.should eq("8 #{operator} #{literal}")

        result = AdamasV2::NativeSliceCompiler.new(FLOOR_DIVISION_NATIVE_MANIFEST).compile(
          revision,
          output,
          FLOOR_DIVISION_NATIVE_TARGET,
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
        String.new(revision.bytes[range.start_byte.to_i...range.end_byte.to_i]).should eq(text)
        floor_division_native_no_artifacts(workspace, output)
      end
    ensure
      workspace.remove
    end
  end

  it "preserves ordinary owner-static Int32 arithmetic execution" do
    workspace = FloorDivisionNativeWorkspace.new
    output = workspace.absolute("int32-output")
    begin
      source = <<-CRYSTAL
        class FloorDivisionNativeControl
          def self.answer : Int32
            7 + 5
          end
        end
        FloorDivisionNativeControl.answer()
        CRYSTAL
      revision = floor_division_native_revision(source, "int32-control")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      result = AdamasV2::NativeSliceCompiler.new(FLOOR_DIVISION_NATIVE_MANIFEST).compile(
        revision,
        output,
        FLOOR_DIVISION_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_true, result.diagnostic.try(&.message)
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
      stdout.to_s.should eq("VALUE 12\n")
      stderr.to_s.should eq("")
      Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
    ensure
      workspace.remove
    end
  end
end
