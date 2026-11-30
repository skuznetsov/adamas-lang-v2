require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private CHARACTER_LITERAL_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private CHARACTER_LITERAL_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class CharacterLiteralNativeWorkspace
  getter root : String

  @identity : File::Info?
  @owned : Bool

  def initialize
    @root = ""
    @identity = nil
    @owned = false
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-character-native-#{Random::Secure.rand(UInt64).to_s(16)}")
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
    raise "could not reserve a private Char-native workspace" unless @owned
    begin
      verify_identity!
    rescue error : Exception
      remove
      raise error
    end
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
    raise "Char-native workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "Char-native workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "Char-native workspace identity changed" unless identity = @identity
    raise "Char-native workspace identity changed" unless identity.same_file?(info)
  end
end

private def character_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("character-native-#{label}", "mem://character-native/#{label}", "root"),
    source.to_slice
  )
end

private def character_native_no_artifacts(workspace : CharacterLiteralNativeWorkspace, output : String) : Nil
  File.exists?(output).should be_false
  File.symlink?(output).should be_false
  Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
end

describe AdamasV2::NativeSliceCompiler do
  it "parses a Char leaf but refuses native lowering without publishing output or staging" do
    workspace = CharacterLiteralNativeWorkspace.new
    output = workspace.absolute("char-output")
    begin
      revision = character_native_revision("'!'\n", "refusal")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      literal = tree.nodes.find(&.kind.char_literal?).not_nil!
      literal.span.validate_for!(revision)
      literal.span.start_byte.should eq(0_i64)
      literal.span.end_byte.should eq(3_i64)
      String.new(revision.bytes[literal.span.start_byte.to_i...literal.span.end_byte.to_i]).should eq("'!'")

      result = AdamasV2::NativeSliceCompiler.new(CHARACTER_LITERAL_NATIVE_MANIFEST).compile(
        revision,
        output,
        CHARACTER_LITERAL_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_false
      result.executable_path.should be_nil
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.message.should eq("syntax node is outside the scalar slice")
      range = diagnostic.range.as(AdamasV2::SourceSpan)
      range.validate_for!(revision)
      range.start_byte.should eq(literal.span.start_byte)
      range.end_byte.should eq(literal.span.end_byte)
      character_native_no_artifacts(workspace, output)
    ensure
      workspace.remove
    end
  end

  it "keeps an existing Int32 scalar execution control independent of Char refusal" do
    workspace = CharacterLiteralNativeWorkspace.new
    output = workspace.absolute("int32-output")
    begin
      revision = character_native_revision("42\n", "int32-control")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      result = AdamasV2::NativeSliceCompiler.new(CHARACTER_LITERAL_NATIVE_MANIFEST).compile(
        revision,
        output,
        CHARACTER_LITERAL_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_true, result.diagnostic.try(&.message)
      File.directory?(output).should be_true
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
      stdout.to_s.should eq("VALUE 42\n")
      stderr.to_s.should eq("")
      Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
    ensure
      workspace.remove
    end
  end
end
