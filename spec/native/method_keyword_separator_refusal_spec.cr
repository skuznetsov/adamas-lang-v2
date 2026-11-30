require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private METHOD_KEYWORD_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private METHOD_KEYWORD_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private class MethodKeywordNativeWorkspace
  getter root : String

  @identity : File::Info?
  @owned : Bool

  def initialize
    @root = ""
    @identity = nil
    @owned = false
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-method-keyword-native-#{Random::Secure.rand(UInt64).to_s(16)}")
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
    raise "could not reserve a private method-keyword workspace" unless @owned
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
    raise "method-keyword workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "method-keyword workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "method-keyword workspace identity changed" unless identity = @identity
    raise "method-keyword workspace identity changed" unless identity.same_file?(info)
  end
end

private def method_keyword_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-keyword-native-#{label}", "mem://method-keyword-native/#{label}", "root"),
    source.to_slice
  )
end

private def method_keyword_native_no_artifacts(workspace : MethodKeywordNativeWorkspace, output : String) : Nil
  File.exists?(output).should be_false
  File.symlink?(output).should be_false
  Dir.glob(File.join(workspace.root, ".#{File.basename(output)}.adamas-native-*")).should be_empty
end

describe AdamasV2::NativeSliceCompiler do
  it "refuses native lowering for a parsed method keyword separator without output or staging" do
    workspace = MethodKeywordNativeWorkspace.new
    output = workspace.absolute("keyword-output")
    begin
      source = "class KeywordNativeProbe\n  def value(item : Int32, *, required : Bool) : Bool\n    required\n  end\nend\n"
      revision = method_keyword_native_revision(source, "refusal")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      marker = tree.nodes.find(&.kind.method_keyword_separator?).not_nil!
      marker.span.validate_for!(revision)
      marker.span.end_byte.should eq(marker.span.start_byte + 1)
      String.new(revision.bytes[marker.span.start_byte.to_i...marker.span.end_byte.to_i]).should eq("*")

      result = AdamasV2::NativeSliceCompiler.new(METHOD_KEYWORD_NATIVE_MANIFEST).compile(
        revision,
        output,
        METHOD_KEYWORD_NATIVE_TARGET,
        "debug",
        true
      )
      result.success?.should be_false
      result.executable_path.should be_nil
      result.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic_span = result.diagnostic.not_nil!.range.as(AdamasV2::SourceSpan)
      diagnostic_span.validate_for!(revision)
      method_keyword_native_no_artifacts(workspace, output)
    ensure
      workspace.remove
    end
  end

  it "preserves ordinary Int32 scalar execution" do
    workspace = MethodKeywordNativeWorkspace.new
    output = workspace.absolute("int32-output")
    begin
      revision = method_keyword_native_revision("42\n", "int32-control")
      parsed = AdamasV2::Parser.new(revision).parse
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      result = AdamasV2::NativeSliceCompiler.new(METHOD_KEYWORD_NATIVE_MANIFEST).compile(
        revision,
        output,
        METHOD_KEYWORD_NATIVE_TARGET,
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
